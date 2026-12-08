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

  /// Whether an online session holds activity the server has not acknowledged: its last activity
  /// is later than the last one a `/sync` carried. A session from before v113 with listening but
  /// no recorded activity counts, so it keeps today's behaviour.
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
    var tail = OutboxOperationRecord(
      accountId: session.accountId,
      clientOperationId: UUID().uuidString,
      entityKey: "session:\(session.clientSessionId)",
      podcastEpisodeId: nil,
      operationKind: OutboxOperationKind.sessionTailUpload.rawValue,
      coalescingKey: "session:\(session.clientSessionId):tail",
      payloadVersion: 1,
      localSequence: rows.map(\.localSequence).max() ?? session.lastLocalSequence,
      payloadCurrentTime: session.globalPosition,
      // The whole session's listening: `local-all` replaces the server's figure, so an ambiguous
      // `/sync` that did land is not counted twice.
      payloadAccumulatedDeltaSeconds: session.acknowledgedListenedSeconds + session.listenedDeltaSeconds,
      payloadDurationSeconds: session.duration,
      playbackSessionId: sessionId,
      reachedAt: session.lastActivityAt,
      payloadTailPhase: SessionTailPhase.close.rawValue)
    try OutboxStore.insertRespectingItemQuarantine(db, record: &tail)
    return true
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
  /// acknowledgement does, applying PSW.5 when the server kept newer progress. Any row a late
  /// tick queued for the session goes with it (`playbackSessionId` cascades). Returns the
  /// session's identity, for the caller to offer a replacement session to a player still using
  /// it, or `nil` if the session was already gone.
  @discardableResult
  public func acknowledgeSessionTail(
    operationId: Int64, sessionId: Int64, progressNotSynced: Bool
  ) async throws -> PlaybackSessionGoneOutcome? {
    try await database.writeAsync { db in
      defer { _ = try? OutboxOperationRecord.deleteOne(db, key: operationId) }
      guard let session = try PlaybackSessionRecord.fetchOne(db, key: sessionId) else { return nil }
      if progressNotSynced {
        try OutboxStore.deleteSupersededLocalPlayback(
          db, accountId: session.accountId, itemId: session.itemId,
          podcastEpisodeId: session.podcastEpisodeId)
      }
      let itemServerId = try ItemRecord.fetchOne(db, key: session.itemId)?.serverItemId
      let episodeServerId = try session.podcastEpisodeId.flatMap {
        try PodcastEpisodeRecord.fetchOne(db, key: $0)?.serverEpisodeId
      }
      _ = try session.delete(db)
      return itemServerId.map {
        PlaybackSessionGoneOutcome(
          accountId: session.accountId, itemServerId: $0, episodeServerId: episodeServerId)
      }
    }
  }
}
