import Foundation
import GRDB

/// When this device reached the writes that protect an identity's audio position from a pull
/// (PSW.6). The merge keeps local only while the newest of them was reached at or after the
/// incoming server row's `lastUpdate`, so a write queued hours ago cannot outrank a newer listen
/// on another device.
extension MediaProgressDAO {
  /// The newest reached-at across every unacknowledged write that protects `identity`'s audio
  /// position or shared finish: item-keyed outbox rows, an online session's unacknowledged rows,
  /// and a local session the server has not yet seen. `nil` when there is no such write, or when
  /// any of them has no known time (an explicit user operation, a reset, a row from before v113):
  /// an unknown time keeps protecting, as before.
  public func pendingAudioReachedAtAsync(
    accountId: Int64, identity: MediaProgressIdentity
  ) async throws -> Date? {
    try await database.readAsync { db in
      try Self.pendingAudioReachedAt(db, accountId: accountId, identity: identity)
    }
  }

  public func pendingAudioReachedAt(
    accountId: Int64, identity: MediaProgressIdentity
  ) throws -> Date? {
    try database.read { db in
      try Self.pendingAudioReachedAt(db, accountId: accountId, identity: identity)
    }
  }

  static func pendingAudioReachedAt(
    _ db: Database, accountId: Int64, identity: MediaProgressIdentity
  ) throws -> Date? {
    var times: [Date?] = []
    if let item = try ItemRecord.fetchOne(db, key: identity.itemId) {
      let rows =
        try OutboxOperationRecord
        .filter(Column("accountId") == accountId)
        .filter(Column("entityKey") == item.serverItemId)
        .filter(Column("podcastEpisodeId") == identity.podcastEpisodeId)
        .filter(Self.audioClaimKinds.contains(Column("operationKind")))
        .filter(Self.unacknowledgedStates.contains(Column("state")))
        .fetchAll(db)
      times += rows.map(Self.reachedAt(of:))
    }
    times += try Self.pendingSessionClaims(db, accountId: accountId, identity: identity)
      .map(Self.reachedAt(of:))
    guard !times.isEmpty, !times.contains(where: { $0 == nil }) else { return nil }
    return times.compactMap(\.self).max()
  }

  /// When this device last listened to a book or episode, if that has yet to be sent. The server
  /// refuses listening older than its row, so a place reached before it must not be stamped after it.
  public func unsentListeningReachedAtAsync(
    accountId: Int64, serverItemId: String, podcastEpisodeId: Int64? = nil, offlineOnly: Bool = false
  ) async throws -> Date? {
    try await database.readAsync { db in
      try Date.fetchOne(
        db,
        sql: """
          SELECT \(OutboxStore.unsentListeningSQL(accountId: "item.accountId", itemId: "item.id", episodeId: "?", offlineOnly: offlineOnly))
          FROM item WHERE item.accountId = ? AND item.serverItemId = ?
          """,
        arguments: [podcastEpisodeId, accountId, serverItemId])
    }
  }

  /// Whether sending `operation`'s place would undo a later one: the server has answered an upload of
  /// later listening from a sitting still kept here, or, once that has closed and gone, the server's
  /// row is at the place this device is at now. A refused upload counts, since the row was newer. A finish
  /// this device still shows and the server does not was undone by nothing here, so it is still wanted.
  /// `serverPlace` is nil when the server's row was not read, or there was none.
  public func hasSentPlaceSinceAsync(
    _ operation: OutboxOperationRecord, serverPlace: Double?, serverIsFinished: Bool
  ) async throws -> Bool {
    try await database.readAsync { db in
      guard
        let itemId = try ItemRecord
          .filter(Column("accountId") == operation.accountId)
          .filter(Column("serverItemId") == operation.entityKey)
          .fetchOne(db)?.id
      else { return false }
      let episodeId = operation.podcastEpisodeId
      let identity: MediaProgressIdentity =
        episodeId.map { .episode(itemId: itemId, podcastEpisodeId: $0) } ?? .item(itemId: itemId)
      let local = try Self.fetchProgress(db, accountId: operation.accountId, identity: identity)
      if operation.payloadIsFinished == true, local?.isFinished == true, serverIsFinished == false { return false }
      if let reachedAt = operation.reachedAt,
        try PlaybackSessionRecord
          .filter(Column("accountId") == operation.accountId)
          .filter(Column("itemId") == itemId)
          .filter(Column("podcastEpisodeId") == episodeId)
          .filter(Column("acknowledgedActivityAt") > reachedAt)
          .isEmpty(db) == false
      {
        return true
      }
      guard let local, let serverPlace else { return false }
      return local.isFinished == serverIsFinished && abs(local.currentTime - serverPlace) < 0.001
    }
  }

  /// Sessions whose position the server has not acknowledged: an online session with an
  /// unacknowledged outbox row, an open local session with activity, and a closed session of either kind whose
  /// upload is still queued (held for skew, or retrying).
  static func pendingSessionClaims(
    _ db: Database, accountId: Int64, identity: MediaProgressIdentity
  ) throws -> [PlaybackSessionRecord] {
    var arguments: StatementArguments = [
      accountId, identity.itemId, identity.podcastEpisodeId,
      PlaybackSessionState.active.rawValue,
      PlaybackSessionState.active.rawValue, PlaybackSessionState.closedAwaitingUpload.rawValue,
    ]
    arguments += StatementArguments(Self.unacknowledgedStates)
    return try PlaybackSessionRecord.fetchAll(
      db,
      sql: """
        SELECT playbackSession.* FROM playbackSession
        WHERE accountId = ? AND itemId = ? AND podcastEpisodeId IS ?
          AND (
            (isOffline = 1 AND state = ? AND \(PlaybackSessionStore.hadActivitySQL))
            OR (
              state IN (?, ?)
              AND EXISTS (
                SELECT 1 FROM outboxOperation
                WHERE outboxOperation.playbackSessionId = playbackSession.id
                  AND outboxOperation.state IN (?, ?, ?, ?)
              )
            )
          )
        """,
      arguments: arguments)
  }

  /// Whether a sitting holds listening or a seek the server has not got: all that a reset made elsewhere
  /// has to give way to (ADR 0011). One the server has all of, or with only an empty close to send, does not.
  public func hasUnsentSessionActivityAsync(
    accountId: Int64, identity: MediaProgressIdentity
  ) async throws -> Bool {
    try await database.readAsync { db in
      try Self.hasUnsentSessionActivity(db, accountId: accountId, identity: identity)
    }
  }

  static func hasUnsentSessionActivity(
    _ db: Database, accountId: Int64, identity: MediaProgressIdentity
  ) throws -> Bool {
    try pendingSessionClaims(db, accountId: accountId, identity: identity)
      .contains(where: PlaybackSessionStore.hasUnacknowledgedActivity)
  }

  /// A session's claim is its last activity. One that never had any (only opened) claims its start,
  /// so a newer write elsewhere wins. One with listening but no recorded activity predates v113.
  private static func reachedAt(of session: PlaybackSessionRecord) -> Date? {
    if let lastActivityAt = session.lastActivityAt { return lastActivityAt }
    return PlaybackSessionStore.hadActivity(session) ? nil : session.startedAt
  }

  private static func reachedAt(of operation: OutboxOperationRecord) -> Date? {
    guard operation.operationKind == OutboxOperationKind.progress.rawValue,
      !operation.coalescingKey.hasPrefix(OutboxStore.explicitCoalescingKeyPrefix)
    else { return nil }
    return operation.reachedAt
  }

  /// Every kind `hasUnacknowledgedLocalOperation` counts for the audio position or shared finish.
  /// A reset or a dedicated finish carries no reached-at, so it always protects.
  private static let audioClaimKinds: [String] = [
    OutboxOperationKind.progress.rawValue,
    OutboxOperationKind.progressReset.rawValue,
    OutboxOperationKind.sharedFinish.rawValue,
    OutboxOperationKind.ebookReset.rawValue,
  ]

  static let unacknowledgedStates: [String] = [
    OutboxOperationState.pending.rawValue,
    OutboxOperationState.sending.rawValue,
    OutboxOperationState.retryWaiting.rawValue,
    OutboxOperationState.needsResolution.rawValue,
  ]

  /// A pull applied a server row stamped `serverUpdatedAt` over `identity`'s audio position after
  /// the merge found every pending write reached earlier. Unsent automatic `progress` rows reached
  /// before that stamp are superseded: left queued, the drain would push the abandoned position
  /// back. Explicit user operations and rows with no reached-at are kept, as are rows reached at
  /// or after the stamp (a tick that raced the pull), and finish assertions unless the finish
  /// flag was applied too.
  static func deleteSupersededAutomaticProgress(
    _ db: Database, accountId: Int64, identity: MediaProgressIdentity, serverUpdatedAt: Date,
    includingFinishAssertions: Bool
  ) throws {
    guard let item = try ItemRecord.fetchOne(db, key: identity.itemId) else { return }
    var request =
      OutboxOperationRecord
      .filter(Column("accountId") == accountId)
      .filter(Column("entityKey") == item.serverItemId)
      .filter(Column("podcastEpisodeId") == identity.podcastEpisodeId)
      .filter(Column("operationKind") == OutboxOperationKind.progress.rawValue)
      .filter(OutboxStore.mergeableStates.map(\.rawValue).contains(Column("state")))
      .filter(Column("reachedAt") != nil && Column("reachedAt") < serverUpdatedAt)
      .filter(!Column("coalescingKey").like("\(OutboxStore.explicitCoalescingKeyPrefix)%"))
    if !includingFinishAssertions {
      request = request.filter(Column("payloadIsFinished") == nil || Column("payloadIsFinished") == false)
    }
    _ = try request.deleteAll(db)
  }
}

extension MediaProgressDAO {
  private static func pendingStartWrite(
    _ db: Database, accountId: Int64, identity: MediaProgressIdentity
  ) throws -> Bool {
    try hasUnacknowledgedLocalOperation(db, accountId: accountId, identity: identity, field: .sharedFinish)
      || !pendingSessionClaims(db, accountId: accountId, identity: identity).isEmpty
  }

  public func hasPendingStartWrite(accountId: Int64, identity: MediaProgressIdentity) async throws -> Bool {
    try await database.readAsync { db in
      try Self.pendingStartWrite(db, accountId: accountId, identity: identity)
    }
  }

  /// A pull or local action could have committed while the verification GET was in flight.
  public func applyVerifiedStart(
    accountId: Int64, identity: MediaProgressIdentity, expected: MediaProgressRecord,
    position: Double, isFinished: Bool, reset: Bool, stamp: Date?
  ) async throws -> Double {
    try await database.writeAsync { db in
      let current = try Self.fetchProgress(db, accountId: accountId, identity: identity)
      guard current == expected,
        try !Self.pendingStartWrite(db, accountId: accountId, identity: identity)
      else { return current?.currentTime ?? expected.currentTime }
      return try Self.upsertServerProgress(
        db, accountId: accountId, identity: identity, currentTime: position,
        isFinished: isFinished,
        serverUpdatedAt: reset ? expected.serverUpdatedAt : stamp
      ).currentTime
    }
  }
}
