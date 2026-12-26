import Foundation
import GRDB

extension OutboxOperationRecord {
  /// A `sessionTailUpload` row's step. A row with no recorded phase has sent nothing yet.
  public var sessionTailPhase: SessionTailPhase {
    payloadTailPhase.flatMap(SessionTailPhase.init(rawValue:)) ?? .close
  }
}

extension PlaybackSessionStore {
  // MARK: - Stale online-session tail (PSW.11)

  /// Whether a session holds activity the server has not acknowledged: its last activity is later
  /// than the last one a `/sync`, or a local session's in-progress upload, carried. A session from
  /// before v113 with listening but no recorded activity counts, so it keeps today's behaviour.
  public static func hasUnacknowledgedActivity(_ session: PlaybackSessionRecord) -> Bool {
    guard let lastActivityAt = session.lastActivityAt else { return hadActivity(session) }
    return lastActivityAt > (session.acknowledgedActivityAt ?? .distantPast)
  }

  /// Replaces a stale online session's queued `/sync` and `/close` rows with one
  /// `sessionTailUpload` row, in one transaction. Each `/sync` replay would overwrite the server's
  /// progress unconditionally, stamped on arrival. The tail row instead closes the session with no
  /// body (which writes no progress) and uploads it through `local-all`, which the server checks
  /// newer-wins and which replaces the session's listening rather than adding to it.
  ///
  /// Returns `false`, changing nothing, unless the session is an online one with a server id and
  /// every one of its rows is still unsent, so no `/sync` is in flight and none is parked for
  /// resolution.
  public func convertStaleSessionTail(sessionId: Int64) async throws -> Bool {
    try await database.writeAsync { db in
      try Self.convertStaleSessionTail(db, sessionId: sessionId)
    }
  }

  static func convertStaleSessionTail(_ db: Database, sessionId: Int64) throws -> Bool {
    guard let session = try PlaybackSessionRecord.fetchOne(db, key: sessionId),
      session.isOffline == false, session.serverSessionId != nil, session.state == .active
    else { return false }
    let rows =
      try OutboxOperationRecord
      .filter(Column("playbackSessionId") == sessionId)
      .fetchAll(db)
    let sessionKinds = [OutboxOperationKind.sessionSync.rawValue, OutboxOperationKind.sessionClose.rawValue]
    guard rows.isEmpty == false,
      rows.allSatisfy({
        sessionKinds.contains($0.operationKind) && OutboxStore.mergeableStates.contains($0.state)
      })
    else { return false }

    _ = try OutboxOperationRecord.filter(Column("playbackSessionId") == sessionId).deleteAll(db)
    try insertTail(
      db, session: session, sessionId: sessionId,
      localSequence: rows.map(\.localSequence).max() ?? session.lastLocalSequence, phase: .close)
    return true
  }

  private static func insertTail(
    _ db: Database, session: PlaybackSessionRecord, sessionId: Int64, localSequence: Int64,
    phase: SessionTailPhase
  ) throws {
    var tail = OutboxOperationRecord(
      accountId: session.accountId,
      clientOperationId: UUID().uuidString,
      entityKey: "session:\(session.clientSessionId)",
      podcastEpisodeId: nil,
      operationKind: OutboxOperationKind.sessionTailUpload.rawValue,
      coalescingKey: "session:\(session.clientSessionId):tail",
      payloadVersion: 1,
      localSequence: localSequence,
      payloadCurrentTime: session.globalPosition,
      // The whole session's listening: `local-all` replaces the server's figure, so an ambiguous
      // `/sync` that did land is not counted twice.
      payloadAccumulatedDeltaSeconds: session.acknowledgedListenedSeconds + session.listenedDeltaSeconds,
      payloadDurationSeconds: session.duration,
      playbackSessionId: sessionId,
      reachedAt: session.lastActivityAt,
      payloadTailPhase: phase.rawValue)
    try OutboxStore.insertRespectingItemQuarantine(db, record: &tail)
  }

  /// Records that the tail's body-less close was answered (or the session was already gone), so
  /// a crash before the upload resumes at the upload rather than closing again.
  public func markSessionTailClosed(operationId: Int64) async throws {
    try await database.writeAsync { db in
      guard var operation = try OutboxOperationRecord.fetchOne(db, key: operationId) else {
        throw OutboxStoreError.operationNotFound(operationId)
      }
      operation.payloadTailPhase = SessionTailPhase.upload.rawValue
      try operation.update(db)
    }
  }

  /// The tail upload was accepted: deletes the operation and the session, as a close
  /// acknowledgement does, applying PSW.5 when the server kept newer progress. If the listener
  /// resumed on the session while the tail was being sent, a follow-up tail replaces it instead
  /// (`replaceAcceptedTail`). Returns the session's identity, for the caller to offer a
  /// replacement session to a player still using it, or `nil` if the session was already gone.
  @discardableResult
  public func acknowledgeSessionTail(
    operationId: Int64, sessionId: Int64, progressNotSynced: Bool
  ) async throws -> PlaybackSessionGoneOutcome? {
    try await database.writeAsync { db in
      defer { _ = try? OutboxOperationRecord.deleteOne(db, key: operationId) }
      guard let session = try PlaybackSessionRecord.fetchOne(db, key: sessionId) else { return nil }
      if let tail = try OutboxOperationRecord.fetchOne(db, key: operationId),
        Self.hasActivity(session, beyond: tail)
      {
        // The follow-up claims the newer activity, so PSW.5 waits for the server's answer to it.
        try Self.replaceAcceptedTail(db, tail: tail, session: session, sessionId: sessionId)
      } else {
        if progressNotSynced {
          try OutboxStore.deleteSupersededLocalPlayback(
            db, session: session, reachedBy: session.lastActivityAt ?? session.updatedAt)
        }
        _ = try session.delete(db)
      }
      let itemServerId = try ItemRecord.fetchOne(db, key: session.itemId)?.serverItemId
      let episodeServerId = try session.podcastEpisodeId.flatMap {
        try PodcastEpisodeRecord.fetchOne(db, key: $0)?.serverEpisodeId
      }
      return itemServerId.map {
        PlaybackSessionGoneOutcome(
          accountId: session.accountId, itemServerId: $0, episodeServerId: episodeServerId)
      }
    }
  }

  /// Whether the session was listened to or moved after `tail` froze its totals.
  private static func hasActivity(
    _ session: PlaybackSessionRecord, beyond tail: OutboxOperationRecord
  ) -> Bool {
    session.lastActivityAt != tail.reachedAt
      || session.acknowledgedListenedSeconds + session.listenedDeltaSeconds
        > (tail.payloadAccumulatedDeltaSeconds ?? 0)
  }

  /// Folds what was heard while a tail waited into the tail as it is sent, and drops the `/sync` and
  /// `/close` rows that carried it. The first upload of a title with no progress row creates one
  /// stamped on arrival, and the server then refuses anything reached earlier, so an older place
  /// sent ahead of a newer one would win.
  static func catchUpWaitingTail(_ db: Database, tail: inout OutboxOperationRecord) throws {
    guard let sessionId = tail.playbackSessionId,
      let session = try PlaybackSessionRecord.fetchOne(db, key: sessionId), hasActivity(session, beyond: tail)
    else { return }
    try refreshTail(db, tail: &tail, session: session)
    let replaced = [OutboxOperationKind.sessionSync, .sessionClose].map(\.rawValue)
    _ =
      try OutboxOperationRecord
      .filter(Column("playbackSessionId") == sessionId)
      .filter(replaced.contains(Column("operationKind")))
      .filter(OutboxStore.mergeableStates.map(\.rawValue).contains(Column("state")))
      .deleteAll(db)
  }

  /// Ticks keep landing on a session while its tail is on the wire. Their `/sync` rows are useless
  /// once the tail has closed the server session, so they become one more upload of the whole session,
  /// which `local-all` lets replace the first. The session leaves `.active` so the player can be
  /// given a replacement.
  private static func replaceAcceptedTail(
    _ db: Database, tail: OutboxOperationRecord, session: PlaybackSessionRecord, sessionId: Int64
  ) throws {
    var session = session
    let accepted = tail.payloadAccumulatedDeltaSeconds ?? 0
    session.listenedDeltaSeconds += session.acknowledgedListenedSeconds - accepted
    session.acknowledgedListenedSeconds = accepted
    session.acknowledgedActivityAt = OutboxStore.later(session.acknowledgedActivityAt, tail.reachedAt)
    if session.state == .active { session.state = .closedAwaitingUpload }
    session.closePending = false
    try session.update(db)
    _ = try OutboxOperationRecord.filter(Column("playbackSessionId") == sessionId).deleteAll(db)
    try insertTail(
      db, session: session, sessionId: sessionId, localSequence: session.lastLocalSequence, phase: .upload)
  }

  /// Brings an unsent tail up to date with its session, so the rows queued behind it can go.
  static func refreshTail(
    _ db: Database, tail: inout OutboxOperationRecord, session: PlaybackSessionRecord
  ) throws {
    tail.localSequence = max(tail.localSequence, session.lastLocalSequence)
    tail.payloadCurrentTime = session.globalPosition
    tail.payloadAccumulatedDeltaSeconds = session.acknowledgedListenedSeconds + session.listenedDeltaSeconds
    tail.payloadDurationSeconds = session.duration
    tail.reachedAt = session.lastActivityAt
    try tail.update(db)
  }
}
