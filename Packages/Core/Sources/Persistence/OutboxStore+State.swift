import Foundation
import GRDB

extension OutboxStore {
  /// Fixed privacy-safe terminal reason for work owned by a server item whose identity collides
  /// with a device namespace. These rows are audit evidence, not user-retryable server failures.
  static let quarantinedItemDeadLetterReason = "quarantinedItemIdentity"

  private static let queuedStateValues = [OutboxOperationState.pending, .retryWaiting]
    .map(\.rawValue)

  /// Inserts an operation in its final durable state. When either the operation's server item
  /// key or its playback-session owner is quarantined, the row is born terminal inside this same
  /// transaction; no observer can ever see runnable work for the invalid identity.
  static func insertRespectingItemQuarantine(
    _ db: Database, record: inout OutboxOperationRecord
  ) throws {
    if let quarantineItemID = try quarantineItemID(db, for: record) {
      record.state = .deadLetter
      record.nextAttemptAt = nil
      record.deadLetterReason = Self.quarantinedItemDeadLetterReason
      try incrementTerminalizedOperationCount(db, itemID: quarantineItemID)
    }
    try record.insert(db)
  }

  /// Applies the same invariant to a coalesced row. An already-terminal quarantine audit row can
  /// absorb a later payload update without inflating the marker count or becoming retryable.
  static func updateRespectingItemQuarantine(
    _ db: Database, record: inout OutboxOperationRecord
  ) throws {
    if let quarantineItemID = try quarantineItemID(db, for: record) {
      let newlyTerminalized =
        record.state != .deadLetter
        || record.deadLetterReason != Self.quarantinedItemDeadLetterReason
      record.state = .deadLetter
      record.nextAttemptAt = nil
      record.deadLetterReason = Self.quarantinedItemDeadLetterReason
      if newlyTerminalized {
        try incrementTerminalizedOperationCount(db, itemID: quarantineItemID)
      }
    }
    try record.update(db)
  }

  private static func quarantineItemID(
    _ db: Database, for record: OutboxOperationRecord
  ) throws -> Int64? {
    try Int64.fetchOne(
      db,
      sql: """
        SELECT itemQuarantine.itemId
        FROM itemQuarantine
        WHERE itemQuarantine.accountId = ?
          AND (
            itemQuarantine.serverItemId = ?
            OR itemQuarantine.itemId = (
              SELECT playbackSession.itemId
              FROM playbackSession
              WHERE playbackSession.id = ?
                AND playbackSession.accountId = ?
            )
          )
        LIMIT 1
        """,
      arguments: [
        record.accountId, record.entityKey, record.playbackSessionId, record.accountId,
      ])
  }

  private static func incrementTerminalizedOperationCount(
    _ db: Database, itemID: Int64
  ) throws {
    try db.execute(
      sql: """
        UPDATE itemQuarantine
        SET terminalizedOperationCount = terminalizedOperationCount + 1
        WHERE itemId = ?
        """,
      arguments: [itemID])
  }

  /// Outbound operations are keyed by the server item ID, except playback-session operations,
  /// which carry the item's local ID through `playbackSessionId`. Keep both forms behind one
  /// selection predicate so a durable quarantine marker is observed by every outbound drain path
  /// even after the invalid item itself is reaped. Ordinary soft deletion remains reversible and
  /// must not silently withhold runnable work.
  private static let outboundWorkItemEligibilitySQL = """
    NOT EXISTS (
      SELECT 1
      FROM itemQuarantine AS quarantinedItem
      WHERE quarantinedItem.accountId = outboxOperation.accountId
        AND (
          quarantinedItem.serverItemId = outboxOperation.entityKey
          OR EXISTS (
            SELECT 1
            FROM playbackSession AS operationSession
            WHERE operationSession.id = outboxOperation.playbackSessionId
              AND operationSession.accountId = outboxOperation.accountId
              AND operationSession.itemId = quarantinedItem.itemId
          )
        )
    )
    """

  /// Withholds a session's rows while an audio reset of the same book or episode is unsent: that
  /// reset deletes whatever row the server holds when it is sent, so listening resumed since must
  /// arrive after it. Session rows have their own entity key, so queue order alone cannot say so.
  ///
  /// The stored position is 0 until listening resumes. Rows from before the reset are not withheld:
  /// their zeroed position would recreate the row if it arrived after the DELETE. A reset held for
  /// the user or dead-lettered may never be sent, so it withholds nothing.
  private static let unsentResetEligibilitySQL = """
    NOT EXISTS (
      SELECT 1
      FROM playbackSession AS resumedSession
      JOIN item AS resumedItem ON resumedItem.id = resumedSession.itemId
      JOIN mediaProgress AS resumedProgress
        ON resumedProgress.accountId = resumedSession.accountId
        AND resumedProgress.itemId = resumedSession.itemId
        AND resumedProgress.podcastEpisodeId IS resumedSession.podcastEpisodeId
      JOIN outboxOperation AS unsentReset
        ON unsentReset.accountId = resumedSession.accountId
        AND unsentReset.entityKey = resumedItem.serverItemId
        AND unsentReset.podcastEpisodeId IS resumedSession.podcastEpisodeId
      WHERE resumedSession.id = outboxOperation.playbackSessionId
        AND resumedProgress.currentTime > 0
        AND unsentReset.operationKind = '\(OutboxOperationKind.progressReset.rawValue)'
        AND unsentReset.payloadResetMedium = '\(ProgressResetMedium.audio.rawValue)'
        AND unsentReset.state IN (
          '\(OutboxOperationState.pending.rawValue)',
          '\(OutboxOperationState.sending.rawValue)',
          '\(OutboxOperationState.retryWaiting.rawValue)'
        )
    )
    """

  /// When this device last listened to a book or episode, among sessions with a row still to send.
  /// One held for the user or dead-lettered may never be sent, so it does not count. `offlineOnly` leaves
  /// out streams, whose `/sync` the server takes whatever its time.
  static func unsentListeningSQL(
    accountId: String, itemId: String, episodeId: String = "NULL", offlineOnly: Bool = false
  ) -> String {
    """
    (
      SELECT MAX(COALESCE(heard.lastActivityAt, heard.updatedAt))
      FROM playbackSession AS heard
      JOIN outboxOperation AS heardRow ON heardRow.playbackSessionId = heard.id
      WHERE heard.accountId = \(accountId)
        AND heard.itemId = \(itemId)
        AND heard.podcastEpisodeId IS \(episodeId)
        \(offlineOnly ? "AND heard.isOffline = 1" : "")
        AND (
          heard.lastActivityAt IS NOT NULL OR heard.listenedDeltaSeconds > 0
          OR heard.acknowledgedListenedSeconds > 0
        )
        AND heardRow.state IN (
          '\(OutboxOperationState.pending.rawValue)',
          '\(OutboxOperationState.sending.rawValue)',
          '\(OutboxOperationState.retryWaiting.rawValue)'
        )
    )
    """
  }

  /// Withholds a book's session rows while an older reading position, or an older reset of one, is
  /// unsent. The server has one `lastUpdate` for both places, so whichever was reached first must
  /// arrive first. A reset also puts the listening place back, so nothing may arrive during it. Only the
  /// latest unsent listening is compared, so either every session row waits or the reading does
  /// (`OutboxDrainer.isBehindListening`), never both.
  private static let unsentReadingEligibilitySQL = """
    NOT EXISTS (
      SELECT 1
      FROM playbackSession AS listenedSession
      JOIN item AS listenedItem ON listenedItem.id = listenedSession.itemId
      JOIN outboxOperation AS unsentReading
        ON unsentReading.accountId = listenedSession.accountId
        AND unsentReading.entityKey = listenedItem.serverItemId
      WHERE listenedSession.id = outboxOperation.playbackSessionId
        AND listenedSession.podcastEpisodeId IS NULL
        AND (
          unsentReading.operationKind = '\(OutboxOperationKind.ebookPosition.rawValue)'
          OR (unsentReading.operationKind = '\(OutboxOperationKind.progressReset.rawValue)'
            AND unsentReading.payloadResetMedium = '\(ProgressResetMedium.ebook.rawValue)')
        )
        AND unsentReading.state IN (
          '\(OutboxOperationState.pending.rawValue)',
          '\(OutboxOperationState.sending.rawValue)',
          '\(OutboxOperationState.retryWaiting.rawValue)'
        )
        AND COALESCE(unsentReading.reachedAt, '')
          <= \(unsentListeningSQL(accountId: "listenedSession.accountId", itemId: "listenedSession.itemId"))
    )
    """

  private static let sessionEligibilitySQL = """
    \(unsentResetEligibilitySQL)
    AND \(unsentReadingEligibilitySQL)
    """

  /// Whether a later sitting of the same book or episode has an upload waiting that this one must
  /// not overtake. With no row for the title the server creates one from the first upload it takes,
  /// stamped on arrival, and refuses the later sitting's place from then on. A later sitting the
  /// server has already answered for holds nothing back, so steady playback cannot starve an older
  /// one. Nor does one parked for the user or dead-lettered, which may never be sent.
  ///
  /// Takes one argument, the time by which a closed later sitting's retry would be due. If it is
  /// due, it goes in the same request, ahead of this one.
  private static let laterSittingUnsentSQL = """
    EXISTS (
      SELECT 1
      FROM playbackSession AS sitting
      JOIN playbackSession AS later
        ON later.accountId = sitting.accountId
        AND later.itemId = sitting.itemId
        AND later.podcastEpisodeId IS sitting.podcastEpisodeId
        AND COALESCE(later.lastActivityAt, later.updatedAt)
          > COALESCE(sitting.lastActivityAt, sitting.updatedAt)
      JOIN outboxOperation AS laterUpload ON laterUpload.playbackSessionId = later.id
      WHERE sitting.id = outboxOperation.playbackSessionId
        AND later.acknowledgedActivityAt IS NULL
        AND (
          (laterUpload.operationKind = '\(OutboxOperationKind.localSessionProgress.rawValue)'
            AND laterUpload.state IN (
              '\(OutboxOperationState.pending.rawValue)',
              '\(OutboxOperationState.sending.rawValue)',
              '\(OutboxOperationState.retryWaiting.rawValue)'
            ))
          OR (laterUpload.operationKind = '\(OutboxOperationKind.localSessionUpload.rawValue)'
            AND laterUpload.state = '\(OutboxOperationState.retryWaiting.rawValue)'
            AND laterUpload.nextAttemptAt > ?)
        )
    )
    """

  /// The allowed-transition matrix; any other pair makes `transition(operationId:to:)` throw.
  ///
  /// - `pending -> sending`: a drain attempt begins.
  /// - `pending -> needsResolution`: a pull-side conflict flags a mutation never attempted.
  /// - `sending -> pending`: cancellation, or launch recovery after a crash mid-send; neither
  ///   counts as a further attempt.
  /// - `sending -> retryWaiting` / `-> deadLetter` / `-> needsResolution`: the outcomes of a send
  ///   (transient failure, permanent failure, conflict discovered concurrently with the response).
  /// - `retryWaiting -> sending`: the next attempt. `retryWaiting -> needsResolution`: a conflict
  ///   found while waiting.
  /// - `needsResolution -> pending`: resolved and re-queued. `needsResolution -> deadLetter`:
  ///   resolved by discarding.
  /// - `deadLetter -> pending`: a surfaced user action (retry / re-authenticate / refresh
  ///   metadata) re-queues it.
  ///
  /// Every other pair is illegal, including self-transitions and shortcuts such as
  /// `pending -> deadLetter` or `deadLetter -> sending` that skip a send attempt.
  static let legalTransitions: [OutboxOperationState: Set<OutboxOperationState>] = [
    .pending: [.sending, .needsResolution],
    .sending: [.pending, .retryWaiting, .deadLetter, .needsResolution],
    .retryWaiting: [.sending, .needsResolution],
    .needsResolution: [.pending, .deadLetter],
    .deadLetter: [.pending],
  ]

  // MARK: - Transitions

  /// Applies a state transition, throwing `OutboxStoreError.illegalTransition` if `to` is not
  /// reachable from the row's current state (see `legalTransitions`). Entering `sending` records
  /// an attempt; leaving `deadLetter` (or entering any state other than `deadLetter`) clears the
  /// prior dead-letter reason so it never lingers past its relevance.
  @discardableResult
  public func transition(
    operationId: Int64,
    to newState: OutboxOperationState,
    nextAttemptAt: Date? = nil,
    deadLetterReason: String? = nil
  ) throws -> OutboxOperationRecord {
    try database.write { db in
      try Self.transition(
        db,
        operationId: operationId,
        to: newState,
        nextAttemptAt: nextAttemptAt,
        deadLetterReason: deadLetterReason)
    }
  }

  @discardableResult
  public func transitionAsync(
    operationId: Int64,
    to newState: OutboxOperationState,
    nextAttemptAt: Date? = nil,
    deadLetterReason: String? = nil
  ) async throws -> OutboxOperationRecord {
    try await database.writeAsync { db in
      try Self.transition(
        db,
        operationId: operationId,
        to: newState,
        nextAttemptAt: nextAttemptAt,
        deadLetterReason: deadLetterReason)
    }
  }

  private static func transition(
    _ db: Database,
    operationId: Int64,
    to newState: OutboxOperationState,
    nextAttemptAt: Date?,
    deadLetterReason: String?
  ) throws -> OutboxOperationRecord {
    guard var record = try OutboxOperationRecord.fetchOne(db, key: operationId) else {
      throw OutboxStoreError.operationNotFound(operationId)
    }
    guard Self.legalTransitions[record.state]?.contains(newState) == true else {
      throw OutboxStoreError.illegalTransition(from: record.state, to: newState)
    }
    guard record.deadLetterReason != Self.quarantinedItemDeadLetterReason else {
      throw OutboxStoreError.illegalTransition(from: record.state, to: newState)
    }

    if newState == .sending {
      record.attempts += 1
      if record.resetPosition == true,
        record.operationKind == OutboxOperationKind.sessionSync.rawValue
          || record.operationKind == OutboxOperationKind.sessionClose.rawValue,
        let id = record.playbackSessionId, let session = try PlaybackSessionRecord.fetchOne(db, key: id),
        let progress =
          try MediaProgressRecord
          .filter(Column("accountId") == session.accountId)
          .filter(Column("itemId") == session.itemId)
          .filter(Column("podcastEpisodeId") == session.podcastEpisodeId)
          .fetchOne(db), progress.localSequence > record.localSequence
      {
        record.payloadCurrentTime = progress.currentTime
      }
      if record.operationKind == OutboxOperationKind.sessionTailUpload.rawValue {
        try PlaybackSessionStore.catchUpWaitingTail(db, tail: &record)
      }
    }
    record.state = newState
    record.nextAttemptAt = nextAttemptAt
    record.deadLetterReason = newState == .deadLetter ? deadLetterReason : nil
    try record.update(db)
    return record
  }

  // MARK: - Acknowledgement

  /// Deletes the operation only together with `updatingLocalState`'s write to the local
  /// authoritative state, in one transaction.
  public func acknowledge(
    operationId: Int64,
    updatingLocalState: @Sendable (Database) throws -> Void
  ) throws {
    try database.write { db in
      try Self.acknowledge(
        db, operationId: operationId, updatingLocalState: updatingLocalState)
    }
  }

  public func acknowledgeAsync(
    operationId: Int64,
    updatingLocalState: @Sendable (Database) throws -> Void
  ) async throws {
    try await database.writeAsync { db in
      try Self.acknowledge(
        db, operationId: operationId, updatingLocalState: updatingLocalState)
    }
  }

  private static func acknowledge(
    _ db: Database,
    operationId: Int64,
    updatingLocalState: @Sendable (Database) throws -> Void
  ) throws {
    guard let record = try OutboxOperationRecord.fetchOne(db, key: operationId) else {
      throw OutboxStoreError.operationNotFound(operationId)
    }
    try updatingLocalState(db)
    _ = try record.delete(db)
  }

  // MARK: - Queries

  /// A single operation by id, regardless of state. Used by `ResolutionCenter` to re-check
  /// idempotency before acting on a dead-letter/skew row a caller may have fetched a while ago.
  public func fetchOperation(id: Int64) throws -> OutboxOperationRecord? {
    try database.read { db in try OutboxOperationRecord.fetchOne(db, key: id) }
  }

  public func fetchOperationAsync(id: Int64) async throws -> OutboxOperationRecord? {
    try await database.readAsync { db in try OutboxOperationRecord.fetchOne(db, key: id) }
  }

  /// Every `deadLetter`-state operation for this account, across every kind. Input to
  /// `ResolutionCenter`'s dead-letter enumeration.
  public func fetchDeadLetters(accountId: Int64) throws -> [OutboxOperationRecord] {
    try database.read { db in try Self.fetchDeadLetters(db, accountId: accountId) }
  }

  public func fetchDeadLettersAsync(accountId: Int64) async throws -> [OutboxOperationRecord] {
    try await database.readAsync { db in try Self.fetchDeadLetters(db, accountId: accountId) }
  }

  private static func fetchDeadLetters(
    _ db: Database, accountId: Int64
  ) throws -> [OutboxOperationRecord] {
    try OutboxOperationRecord
      .filter(Column("accountId") == accountId)
      .filter(Column("state") == OutboxOperationState.deadLetter.rawValue)
      .filter(
        Column("deadLetterReason") == nil
          || Column("deadLetterReason") != Self.quarantinedItemDeadLetterReason
      )
      .fetchAll(db)
  }

  /// Every `localSessionUpload` row currently held `needsResolution` (skew confirmations). Input to
  /// `ResolutionCenter`'s skew enumeration.
  public func fetchHeldLocalSessionUploads(accountId: Int64) throws -> [OutboxOperationRecord] {
    try database.read { db in try Self.fetchHeldLocalSessionUploads(db, accountId: accountId) }
  }

  public func fetchHeldLocalSessionUploadsAsync(
    accountId: Int64
  ) async throws -> [OutboxOperationRecord] {
    try await database.readAsync { db in
      try Self.fetchHeldLocalSessionUploads(db, accountId: accountId)
    }
  }

  private static func fetchHeldLocalSessionUploads(
    _ db: Database, accountId: Int64
  ) throws -> [OutboxOperationRecord] {
    try OutboxOperationRecord
      .filter(Column("accountId") == accountId)
      .filter(Column("operationKind") == OutboxOperationKind.localSessionUpload.rawValue)
      .filter(Column("state") == OutboxOperationState.needsResolution.rawValue)
      .fetchAll(db)
  }

  /// Queued (unsent) operations for one entity, oldest `localSequence` first, the order the
  /// drain loop must preserve per entity. `id` (insertion order) is an explicit secondary sort:
  /// a `sessionClose` row can tie an already-queued `sessionSync` row's `localSequence` (an
  /// immediate close reuses the session's `lastLocalSequence` rather than minting a new one),
  /// and the secondary key makes "close waits behind earlier sync rows" deterministic.
  public func fetchQueued(accountId: Int64, entityKey: String) throws -> [OutboxOperationRecord] {
    return try database.read { db in
      try OutboxOperationRecord
        .fetchAll(
          db,
          sql: """
            SELECT outboxOperation.*
            FROM outboxOperation
            WHERE outboxOperation.accountId = ?
              AND outboxOperation.entityKey = ?
              AND outboxOperation.state IN (?, ?)
              AND outboxOperation.operationKind != ?
              AND \(Self.outboundWorkItemEligibilitySQL)
              AND \(Self.sessionEligibilitySQL)
            ORDER BY outboxOperation.localSequence, outboxOperation.id
            """,
          // `localSessionUpload` belongs to the `local-all` batch drain alone. It shares its
          // session's `session:` key, so without this filter the ordinary drain would send it as a
          // progress PATCH and delete it on success.
          arguments: [
            accountId, entityKey, Self.queuedStateValues[0], Self.queuedStateValues[1],
            OutboxOperationKind.localSessionUpload.rawValue,
          ])
    }
  }

  /// Every entity key with at least one queued (`pending`/`retryWaiting`) operation for this
  /// account, each listed once regardless of how many queued rows it has. The drain loop uses this
  /// to discover its keyed queues without enumerating operations directly.
  public func distinctQueuedEntityKeys(accountId: Int64) throws -> [String] {
    return try database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT DISTINCT outboxOperation.entityKey
          FROM outboxOperation
          WHERE outboxOperation.accountId = ?
            AND outboxOperation.state IN (?, ?)
            AND outboxOperation.operationKind != ?
            AND \(Self.outboundWorkItemEligibilitySQL)
            AND \(Self.sessionEligibilitySQL)
          """,
        arguments: [
          accountId, Self.queuedStateValues[0], Self.queuedStateValues[1],
          OutboxOperationKind.localSessionUpload.rawValue,
        ])
    }
  }

  /// Every queued (`pending`/`retryWaiting`) `localSessionUpload` operation for this account,
  /// last heard first, capped at `limit`: the bounded-batch input for `OutboxDrainer`'s
  /// `local-all` requests (API-CONVENTIONS.md rule 10). The order is by the time each upload
  /// carries, which is what the server compares, not by `localSequence`, which restarts when a
  /// progress row is deleted.
  ///
  /// With `dueBy`, only rows that may be sent then: `nextAttemptAt` is absent or not after it, and
  /// no later sitting must go first (`laterSittingUnsentSQL`). The filter must run before `LIMIT`,
  /// or a full window of backed-off rows hides every other due row.
  public func fetchQueuedLocalSessionUploads(
    accountId: Int64, limit: Int, dueBy: Date? = nil
  ) throws -> [OutboxOperationRecord] {
    return try database.read { db in
      var arguments: StatementArguments = [
        accountId, OutboxOperationKind.localSessionUpload.rawValue,
        Self.queuedStateValues[0], Self.queuedStateValues[1],
        OutboxOperationKind.localSessionProgress.rawValue, OutboxOperationState.sending.rawValue,
      ]
      var dueSQL = ""
      if let dueBy {
        dueSQL = """
          AND (outboxOperation.nextAttemptAt IS NULL OR outboxOperation.nextAttemptAt <= ?)
          AND NOT \(Self.laterSittingUnsentSQL)
          """
        arguments += [dueBy, dueBy]
      }
      arguments += [limit]
      return
        try OutboxOperationRecord
        .fetchAll(
          db,
          sql: """
            SELECT outboxOperation.*
            FROM outboxOperation
            WHERE outboxOperation.accountId = ?
              AND outboxOperation.operationKind = ?
              AND outboxOperation.state IN (?, ?)
              AND NOT EXISTS (
                -- Rule 10: never two uploads of one session at once. The close deleted any unsent
                -- in-progress row; one still in flight holds the close back until it resolves.
                SELECT 1 FROM outboxOperation AS inProgress
                WHERE inProgress.playbackSessionId = outboxOperation.playbackSessionId
                  AND inProgress.operationKind = ?
                  AND inProgress.state = ?
              )
              AND \(Self.outboundWorkItemEligibilitySQL)
              AND \(Self.sessionEligibilitySQL)
              \(dueSQL)
            ORDER BY (
                SELECT COALESCE(session.lastActivityAt, session.updatedAt)
                FROM playbackSession AS session
                WHERE session.id = outboxOperation.playbackSessionId
              ) DESC, outboxOperation.localSequence DESC, outboxOperation.id DESC
            LIMIT ?
            """,
          arguments: arguments)
    }
  }
}
