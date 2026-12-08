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

  /// Sessions whose position the server has not acknowledged: an online session with an
  /// unacknowledged outbox row, an open local session, and a closed local session whose upload
  /// is still queued (held for skew, or retrying).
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
            (isOffline = 1 AND state = ?)
            OR (
              ((isOffline = 0 AND state = ?) OR (isOffline = 1 AND state = ?))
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
