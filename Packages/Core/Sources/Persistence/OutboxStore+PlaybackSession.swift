import Foundation
import GRDB

extension OutboxStore {
  /// Deletes every unsent progress row this device's playback queued for one identity (position
  /// mirrors and finished assertions). Used by the take-server resolution
  /// (`PlaybackSessionStore.discardHeldLocalUpload(applyingServerCurrentTime:…)`): a surviving
  /// local claim would push the abandoned value back on the next drain. `.sending` rows are left
  /// for the drainer to acknowledge. With `reachedBy`, a row reached later is kept.
  static func deleteUnsentLocalPlaybackProgress(
    _ db: Database, accountId: Int64, entityKey: String, podcastEpisodeId: Int64?, reachedBy: Date? = nil
  ) throws {
    let mergeableStateValues = Self.mergeableStates.map(\.rawValue)
    var claims =
      OutboxOperationRecord
      .filter(Column("accountId") == accountId)
      .filter(Column("entityKey") == entityKey)
      .filter(Column("podcastEpisodeId") == podcastEpisodeId)
      .filter(Column("operationKind") == OutboxOperationKind.progress.rawValue)
      .filter(
        mergeableStateValues.contains(Column("state"))
          || (Column("state") == OutboxOperationState.deadLetter.rawValue
            && Column("deadLetterReason") == Self.quarantinedItemDeadLetterReason)
      )
      .filter(
        Column("coalescingKey") == Self.localSessionProgressCoalescingKey
          || Column("coalescingKey").like("\(Self.playbackFinishedCoalescingKeyPrefix)%")
      )
    if let reachedBy {
      claims = claims.filter(Column("reachedAt") == nil || Column("reachedAt") <= reachedBy)
    }
    _ = try claims.deleteAll(db)
  }

  /// Kinds whose payload carries a session position that reaches the server.
  private static let sessionPositionKinds = [
    OutboxOperationKind.sessionSync, .sessionClose, .localSessionUpload, .localSessionProgress, .sessionTailUpload,
  ].map(\.rawValue)

  /// Moves every unsent position of one identity's sessions to the place an explicit change set,
  /// keeping every listening delta and the time it was heard: an unsent `/sync`, `/close`, local
  /// upload, in-progress upload or tail upload, and a close built later from the session's own
  /// `globalPosition`. Session rows drain beside the change, under their own keys, so any of them
  /// can land after it.
  ///
  /// - A reset deletes the server's row, and an old position would recreate it there. 0 is the
  ///   position a live session reports after `seek(0)`.
  /// - Marking a title finished or unplayed is a PATCH, which a `/sync` or `/close` would undo
  ///   whatever its age. `local-all` is newer-wins, but a PATCH that repeats what the server's row
  ///   already says leaves the row's time alone, so listening from before the change can still be
  ///   newer than the row.
  ///
  /// A `.sending` row is already on the wire and cannot be changed.
  static func moveUnsentSessionPositions(
    _ db: Database, accountId: Int64, itemId: Int64, podcastEpisodeId: Int64?, to position: Double
  ) throws {
    let sessions =
      PlaybackSessionRecord
      .filter(Column("accountId") == accountId)
      .filter(Column("itemId") == itemId)
      .filter(Column("podcastEpisodeId") == podcastEpisodeId)
    let mergeableStateValues = Self.mergeableStates.map(\.rawValue)
    let sessionIds = try sessions.select(Column("id"), as: Int64.self).fetchAll(db)
    guard sessionIds.isEmpty == false else { return }
    _ =
      try OutboxOperationRecord
      .filter(sessionIds.contains(Column("playbackSessionId")))
      .filter(Self.sessionPositionKinds.contains(Column("operationKind")))
      .filter(mergeableStateValues.contains(Column("state")))
      .updateAll(db, Column("payloadCurrentTime").set(to: position), Column("resetPosition").set(to: true))
    // Quarantined and gone sessions are never uploaded.
    let uploadableStates = [PlaybackSessionState.active, .closedAwaitingUpload].map(\.rawValue)
    _ =
      try sessions
      .filter(uploadableStates.contains(Column("state")))
      .updateAll(db, Column("globalPosition").set(to: position))
  }

  /// Enqueues a `sessionSync`-kind mutation, coalescing it into an existing unsent operation for
  /// the same session + coalescing key. Identity is checked against `playbackSessionId` (an
  /// explicit FK), not just the `coalescingKey`/`entityKey` strings. `updatingLocalState` runs in
  /// the outbox write's transaction, so `MediaProgress`, the session row and this outbox row
  /// commit together or not at all.
  @discardableResult
  public func enqueueSessionSync(
    accountId: Int64,
    playbackSessionId: Int64,
    entityKey: String,
    coalescingKey: String,
    localSequence: Int64,
    payload: OutboxSessionPayload,
    clientOperationId: @autoclosure () -> String = UUID().uuidString,
    payloadVersion: Int = 1,
    updatingLocalState: @Sendable (Database) throws -> Void = { _ in }
  ) throws -> OutboxOperationRecord {
    let newClientOperationId = clientOperationId()
    return try database.write { db in
      try updatingLocalState(db)
      return try enqueueSessionSync(
        in: db,
        accountId: accountId,
        playbackSessionId: playbackSessionId,
        entityKey: entityKey,
        coalescingKey: coalescingKey,
        localSequence: localSequence,
        payload: payload,
        clientOperationId: newClientOperationId,
        payloadVersion: payloadVersion)
    }
  }

  func enqueueSessionSync(
    in db: Database,
    accountId: Int64,
    playbackSessionId: Int64,
    entityKey: String,
    coalescingKey: String,
    localSequence: Int64,
    payload: OutboxSessionPayload,
    clientOperationId: String,
    payloadVersion: Int = 1
  ) throws -> OutboxOperationRecord {
    let mergeableStateValues = Self.mergeableStates.map(\.rawValue)
    if var existing =
      try OutboxOperationRecord
      .filter(Column("playbackSessionId") == playbackSessionId)
      .filter(Column("coalescingKey") == coalescingKey)
      .filter(Column("operationKind") == OutboxOperationKind.sessionSync.rawValue)
      .filter(mergeableStateValues.contains(Column("state")))
      .fetchOne(db)
    {
      existing.resetPosition = nil
      existing.payloadCurrentTime = payload.currentTime
      existing.payloadAccumulatedDeltaSeconds =
        (existing.payloadAccumulatedDeltaSeconds ?? 0) + payload.accumulatedDeltaSeconds
      existing.payloadDurationSeconds = payload.durationSeconds
      existing.localSequence = localSequence
      existing.reachedAt = Self.later(existing.reachedAt, payload.reachedAt)
      try Self.updateRespectingItemQuarantine(db, record: &existing)
      return existing
    }

    var record = OutboxOperationRecord(
      accountId: accountId,
      clientOperationId: clientOperationId,
      entityKey: entityKey,
      podcastEpisodeId: nil,
      operationKind: OutboxOperationKind.sessionSync.rawValue,
      coalescingKey: coalescingKey,
      payloadVersion: payloadVersion,
      localSequence: localSequence,
      payloadCurrentTime: payload.currentTime,
      payloadAccumulatedDeltaSeconds: payload.accumulatedDeltaSeconds,
      payloadDurationSeconds: payload.durationSeconds,
      playbackSessionId: playbackSessionId,
      reachedAt: payload.reachedAt)
    try Self.insertRespectingItemQuarantine(db, record: &record)
    return record
  }

  /// Enqueues a `sessionClose`-kind mutation. Close is a coalescing boundary in its own right,
  /// so this always inserts a fresh row rather than merging into an existing `sessionSync` row.
  /// The close row carries only the remainder delta not already captured by an earlier row.
  /// `updatingLocalState` runs in the same transaction as the insert, so the session's frozen
  /// delta/`closePending` and this outbox row commit together or neither does.
  @discardableResult
  public func enqueueSessionClose(
    accountId: Int64,
    playbackSessionId: Int64,
    entityKey: String,
    coalescingKey: String,
    localSequence: Int64,
    payload: OutboxSessionPayload,
    clientOperationId: @autoclosure () -> String = UUID().uuidString,
    payloadVersion: Int = 1,
    updatingLocalState: @Sendable (Database) throws -> Void = { _ in }
  ) throws -> OutboxOperationRecord {
    let newClientOperationId = clientOperationId()
    return try enqueueSessionBoundary(
      operationKind: .sessionClose,
      accountId: accountId,
      playbackSessionId: playbackSessionId,
      entityKey: entityKey,
      coalescingKey: coalescingKey,
      localSequence: localSequence,
      payload: payload,
      clientOperationId: newClientOperationId,
      payloadVersion: payloadVersion,
      updatingLocalState: updatingLocalState)
  }

  /// Enqueues the single `localSessionUpload`-kind row a local session's close produces
  /// (API-CONVENTIONS rule 10). Always inserts a fresh row, as there is nothing to coalesce into
  /// (like `enqueueSessionClose`), and `updatingLocalState` runs in the same transaction as
  /// the insert, so the session's frozen delta/position/state and this outbox row commit together
  /// or neither does.
  @discardableResult
  public func enqueueLocalSessionUpload(
    accountId: Int64,
    playbackSessionId: Int64,
    entityKey: String,
    coalescingKey: String,
    localSequence: Int64,
    payload: OutboxSessionPayload,
    clientOperationId: @autoclosure () -> String = UUID().uuidString,
    payloadVersion: Int = 1,
    updatingLocalState: @Sendable (Database) throws -> Void = { _ in }
  ) throws -> OutboxOperationRecord {
    let newClientOperationId = clientOperationId()
    return try enqueueSessionBoundary(
      operationKind: .localSessionUpload,
      accountId: accountId,
      playbackSessionId: playbackSessionId,
      entityKey: entityKey,
      coalescingKey: coalescingKey,
      localSequence: localSequence,
      payload: payload,
      clientOperationId: newClientOperationId,
      payloadVersion: payloadVersion,
      updatingLocalState: updatingLocalState)
  }

  private func enqueueSessionBoundary(
    operationKind: OutboxOperationKind,
    accountId: Int64,
    playbackSessionId: Int64,
    entityKey: String,
    coalescingKey: String,
    localSequence: Int64,
    payload: OutboxSessionPayload,
    clientOperationId: String,
    payloadVersion: Int,
    updatingLocalState: @Sendable (Database) throws -> Void
  ) throws -> OutboxOperationRecord {
    try database.write { db in
      try updatingLocalState(db)
      var record = OutboxOperationRecord(
        accountId: accountId,
        clientOperationId: clientOperationId,
        entityKey: entityKey,
        podcastEpisodeId: nil,
        operationKind: operationKind.rawValue,
        coalescingKey: coalescingKey,
        payloadVersion: payloadVersion,
        localSequence: localSequence,
        payloadCurrentTime: payload.currentTime,
        payloadAccumulatedDeltaSeconds: payload.accumulatedDeltaSeconds,
        payloadDurationSeconds: payload.durationSeconds,
        playbackSessionId: playbackSessionId)
      try Self.insertRespectingItemQuarantine(db, record: &record)
      return record
    }
  }
}

// MARK: - In-progress local-session upload (PSW.2)

extension OutboxStore {
  /// The entity key an open local session's in-progress upload drains under. Deliberately not the
  /// session's `session:` key: that queue holds the `localSessionUpload` close row.
  public static func localSessionProgressEntityKey(clientSessionId: String) -> String {
    "session-progress:\(clientSessionId)"
  }

  /// Writes the session's one unsent `localSessionProgress` row, replacing its payload rather than
  /// adding to it: `accumulatedDeltaSeconds` is the session's cumulative listening, and
  /// `enqueueProgress`'s additive coalescing would count it twice. A row already `.sending` is left
  /// alone and a new one queues behind it.
  static func enqueueLocalSessionProgress(
    _ db: Database,
    accountId: Int64,
    playbackSessionId: Int64,
    clientSessionId: String,
    localSequence: Int64,
    payload: OutboxSessionPayload
  ) throws {
    let mergeableStateValues = Self.mergeableStates.map(\.rawValue)
    if var existing =
      try OutboxOperationRecord
      .filter(Column("playbackSessionId") == playbackSessionId)
      .filter(Column("operationKind") == OutboxOperationKind.localSessionProgress.rawValue)
      .filter(mergeableStateValues.contains(Column("state")))
      .fetchOne(db)
    {
      existing.payloadCurrentTime = payload.currentTime
      existing.payloadAccumulatedDeltaSeconds = payload.accumulatedDeltaSeconds
      existing.payloadDurationSeconds = payload.durationSeconds
      existing.reachedAt = payload.reachedAt
      existing.localSequence = localSequence
      try Self.updateRespectingItemQuarantine(db, record: &existing)
      return
    }
    let entityKey = localSessionProgressEntityKey(clientSessionId: clientSessionId)
    var record = OutboxOperationRecord(
      accountId: accountId,
      clientOperationId: UUID().uuidString,
      entityKey: entityKey,
      podcastEpisodeId: nil,
      operationKind: OutboxOperationKind.localSessionProgress.rawValue,
      coalescingKey: entityKey,
      payloadVersion: 1,
      localSequence: localSequence,
      payloadCurrentTime: payload.currentTime,
      payloadAccumulatedDeltaSeconds: payload.accumulatedDeltaSeconds,
      payloadDurationSeconds: payload.durationSeconds,
      playbackSessionId: playbackSessionId,
      reachedAt: payload.reachedAt)
    try Self.insertRespectingItemQuarantine(db, record: &record)
  }

  /// Deletes a session's unsent in-progress upload. A `.sending` row is left for the drainer.
  static func deleteUnsentLocalSessionProgress(_ db: Database, playbackSessionId: Int64) throws {
    let mergeableStateValues = Self.mergeableStates.map(\.rawValue)
    _ =
      try OutboxOperationRecord
      .filter(Column("playbackSessionId") == playbackSessionId)
      .filter(Column("operationKind") == OutboxOperationKind.localSessionProgress.rawValue)
      .filter(mergeableStateValues.contains(Column("state")))
      .deleteAll(db)
  }

  /// Deletes a closed session's unsent upload if it says only what `sent`, which the server has just
  /// taken, already said. Returns whether it did.
  static func deleteLocalUpload(_ db: Database, repeating sent: OutboxOperationRecord) throws -> Bool {
    try OutboxOperationRecord
      .filter(Column("playbackSessionId") == sent.playbackSessionId)
      .filter(Column("operationKind") == OutboxOperationKind.localSessionUpload.rawValue)
      .filter(Self.mergeableStates.map(\.rawValue).contains(Column("state")))
      .filter(Column("payloadCurrentTime") == sent.payloadCurrentTime)
      .filter(Column("payloadAccumulatedDeltaSeconds") == sent.payloadAccumulatedDeltaSeconds)
      .filter(Column("reachedAt") == sent.reachedAt)
      .deleteAll(db) > 0
  }

  /// `progressSynced: false` (PSW.5): the server kept a session's listening but its progress was
  /// newer, so this device's unsent automatic claims up to `reachedBy`, the time that upload
  /// carried, are superseded. Deletes the legacy position mirror and finished assertions
  /// (`deleteUnsentLocalPlaybackProgress`). The next pull then adopts the server's value.
  ///
  /// Anything reached later stands: an older sitting is refused as a matter of course once a newer
  /// one has been sent. So does every session's in-progress upload, which also carries listening
  /// and which the server orders for itself.
  static func deleteSupersededLocalPlayback(
    _ db: Database, session: PlaybackSessionRecord, reachedBy: Date
  ) throws {
    guard let item = try ItemRecord.fetchOne(db, key: session.itemId) else { return }
    try deleteUnsentLocalPlaybackProgress(
      db, accountId: session.accountId, entityKey: item.serverItemId,
      podcastEpisodeId: session.podcastEpisodeId, reachedBy: reachedBy)
  }

}
