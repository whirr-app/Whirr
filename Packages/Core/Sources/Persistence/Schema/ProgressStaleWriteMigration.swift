import GRDB

/// v113: when a queued progress write was reached, and when a session last saw activity
/// (progress-stale-write plan, PSW.1).
///
/// - `outboxOperation.reachedAt`: the device time the payload's position was reached. Staleness
///   (`now − reachedAt`) and the time-aware merge read it. `NULL` for rows queued before this
///   migration; the drainer treats that as stale, the merge as "local wins".
/// - `outboxOperation.payloadTailPhase`: a `sessionTailUpload` operation's persisted send phase
///   (`SessionTailPhase`), so a crash between its close and its upload resumes at the upload.
/// - `playbackSession.lastActivityAt`: the last tick with listening, a seek or a finish. Unlike
///   `updatedAt`, which close and session-gone set to "now", it means the device was used.
/// - `playbackSession.acknowledgedActivityAt`: the `lastActivityAt` the last acknowledged `/sync`
///   carried, so a close sends a body only for activity the server has not seen.
enum ProgressStaleWriteMigration {
  static func migrate(_ db: Database) throws {
    try db.alter(table: "outboxOperation") { t in
      t.add(column: "reachedAt", .datetime)
      t.add(column: "payloadTailPhase", .text)
    }
    try db.alter(table: "playbackSession") { t in
      t.add(column: "lastActivityAt", .datetime)
      t.add(column: "acknowledgedActivityAt", .datetime)
    }
  }
}
