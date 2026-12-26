import Foundation
import GRDB

extension MediaProgressDAO {
  /// An unchanged pull can tie the old server observation after upgrade. Fill only its
  /// missing metadata. Neither merge ordering nor any pending local operation is changed.
  static func fillMissingFinish(
    _ db: Database, record: inout MediaProgressRecord,
    date: Date?, stamp: Date?, serverID: String?
  ) throws {
    guard record.isFinished, record.finishedAt == nil, record.origin == .server,
      let date, let stamp, record.serverUpdatedAt?.epochMilliseconds == stamp.epochMilliseconds,
      record.serverProgressId == serverID,
      try ProgressConflictRecord.filter(Column("accountId") == record.accountId)
        .filter(Column("itemId") == record.itemId)
        .filter(Column("podcastEpisodeId") == record.podcastEpisodeId).isEmpty(db)
    else { return }
    record.setServerFinish(true, at: date)
  }

  static func fillEpisodeFinish(_ db: Database, context: PodcastProgressMergeContext, date: Date?) throws {
    guard !context.hasUnacknowledgedLocalOperation, context.incomingIsFinished,
      var record = context.currentProgress, record.finishedAt == nil,
      record.currentTime == context.incomingCurrentTime
    else { return }
    try fillMissingFinish(
      db, record: &record, date: date, stamp: context.incomingServerUpdatedAt,
      serverID: context.incomingServerRow?.progressId)
    if record.finishedAt != nil { try record.update(db, columns: ["finishedAt"]) }
  }
}
