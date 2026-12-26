import Foundation
import GRDB

extension PlaybackSessionStore {
  // MARK: - Session-gone recovery

  /// Resolves a session's item to its server item id, for close-ambiguity reconciliation that
  /// compares against server-side progress without reaching into `ItemRecord`.
  public func serverItemID(forSessionId sessionId: Int64) throws -> String? {
    try database.read { db in
      guard let session = try PlaybackSessionRecord.fetchOne(db, key: sessionId) else { return nil }
      return try ItemRecord.fetchOne(db, key: session.itemId)?.serverItemId
    }
  }

  /// One transaction (API-CONVENTIONS.md rule 11): marks the session `gone` (freeing the account's
  /// active-session slot, as `quarantined` does), removes all its `sessionSync`/`sessionClose`
  /// outbox rows whatever their state, and preserves any position and finished state the server has
  /// not acknowledged through an ordinary `progress`-kind outbox row (never an `id` field). No
  /// other session's rows are touched. The unacknowledged listening delta is zeroed, not carried
  /// into the preserved position or a replacement session: only the session flow records listening
  /// stats (API-CONVENTIONS rule 6) and nothing can acknowledge it. Returns `nil` (a no-op) if the
  /// session no longer exists or its item was never pulled locally, and `nil` after keeping the
  /// upload when a stale tail is queued (`retainQueuedTail`).
  @discardableResult
  public func markSessionGone(sessionId: Int64, now: Date) throws -> PlaybackSessionGoneOutcome? {
    try database.write { db in
      guard var session = try PlaybackSessionRecord.fetchOne(db, key: sessionId) else { return nil }
      if try Self.retainQueuedTail(db, session: &session, now: now) { return nil }
      guard let itemRecord = try ItemRecord.fetchOne(db, key: session.itemId) else { return nil }

      var episodeServerId: String?
      if let episodeRowId = session.podcastEpisodeId {
        episodeServerId = try PodcastEpisodeRecord.fetchOne(db, key: episodeRowId)?.serverEpisodeId
      }
      let isFinished = try Self.fetchProgress(db, session: session)?.isFinished ?? false
      let lastPosition = session.globalPosition

      // Every row for this session (sessionSync and sessionClose, any state) and no other
      // session's (`progress`-kind rows never carry this FK).
      _ = try OutboxOperationRecord.filter(Column("playbackSessionId") == sessionId).deleteAll(db)

      // Preserve the last known position/finished-state through the ordinary one-shot path
      // (`OutboxDrainer`'s `progress`-kind sender never encodes an `id`, per rule 11). A dedicated
      // coalescing key stops this write merging into, and being superseded by, an unrelated
      // pending progress mutation for the same item. A session that was only opened has nothing
      // to preserve, and a write would re-stamp the server row (PSW.9). Nor has one whose last
      // activity the server acknowledged: if the row is missing now, another device reset it, and
      // a write would bring the old position back. An unfinished row omits the flag, since
      // `isFinished: false` zeroes the server position (PSW.7).
      if Self.hasUnacknowledgedActivity(session) {
        _ = try OutboxStore.enqueueProgress(
          db,
          accountId: session.accountId,
          entityKey: itemRecord.serverItemId,
          podcastEpisodeId: session.podcastEpisodeId,
          coalescingKey: "\(OutboxStore.sessionGoneCoalescingKeyPrefix)\(session.clientSessionId)",
          localSequence: session.lastLocalSequence,
          payload: OutboxProgressPayload(
            currentTime: lastPosition, isFinished: isFinished ? true : nil, accumulatedDeltaSeconds: 0,
            reachedAt: session.lastActivityAt))
      }

      session.state = .gone
      session.listenedDeltaSeconds = 0
      session.closePending = false
      session.updatedAt = now
      try session.update(db)

      return PlaybackSessionGoneOutcome(
        accountId: session.accountId, itemServerId: itemRecord.serverItemId, episodeServerId: episodeServerId)
    }
  }

  /// A queued tail closes the server session before uploading it, so a 404 is expected and the
  /// upload still owns the listening. Frees the active-session slot and keeps only the tail row,
  /// brought up to date with anything heard since it was frozen. A tail already on the wire cannot
  /// change, so the rows behind it stay for its acknowledgement to fold in. Returns `false`, changing nothing, when there is no tail.
  private static func retainQueuedTail(
    _ db: Database, session: inout PlaybackSessionRecord, now: Date
  ) throws -> Bool {
    let rows = OutboxOperationRecord.filter(Column("playbackSessionId") == session.id)
    let tailKind = OutboxOperationKind.sessionTailUpload.rawValue
    let unsent = MediaProgressDAO.unacknowledgedStates
    let tails = rows.filter(Column("operationKind") == tailKind).filter(unsent.contains(Column("state")))
    guard var tail = try tails.fetchOne(db) else { return false }
    if tail.state != .sending {
      try refreshTail(db, tail: &tail, session: session)
      _ = try rows.filter(Column("operationKind") != tailKind).deleteAll(db)
    }
    session.state = .closedAwaitingUpload
    session.closePending = false
    session.updatedAt = now
    try session.update(db)
    return true
  }

  /// Whether a session did anything worth preserving. `lastActivityAt` is `nil` on a session from
  /// before it existed (v113), so listening seconds also count.
  static func hadActivity(_ session: PlaybackSessionRecord) -> Bool {
    session.lastActivityAt != nil || session.listenedDeltaSeconds > 0
      || session.acknowledgedListenedSeconds > 0
  }

  /// `hadActivity` for a query over `playbackSession`. An open local session protects its position
  /// only once this holds: play pressed and the app killed before anything was saved leaves one that
  /// says nothing about the book, and stays open until the next launch.
  static let hadActivitySQL = """
    (playbackSession.lastActivityAt IS NOT NULL OR playbackSession.listenedDeltaSeconds > 0
      OR playbackSession.acknowledgedListenedSeconds > 0)
    """

}
