import Foundation
import GRDB

/// What overnight transcription orders downloaded episodes by, beyond Up Next: whether each has
/// been started or finished, when it was last played, and when it was published.
public struct AdSkipOvernightHint: Sendable, Equatable {
  /// Started and not finished. ABS progress or the RSS episode's saved position.
  public var isInProgress: Bool
  public var isFinished: Bool
  /// When this device last listened, else when the server last moved it; nil when unknown.
  public var lastPlayedAt: Date?
  public var publishedAt: Date?

  public init(isInProgress: Bool, isFinished: Bool, lastPlayedAt: Date?, publishedAt: Date?) {
    self.isInProgress = isInProgress
    self.isFinished = isFinished
    self.lastPlayedAt = lastPlayedAt
    self.publishedAt = publishedAt
  }
}

extension AdSkipLocalEpisodeReader {
  /// One hint per completed episode download, ABS and RSS, keyed as `localEpisodes()` keys them.
  public func overnightHints() async throws -> [AdSkipEpisodeIdentity: AdSkipOvernightHint] {
    try await database.readAsync { db in
      var hints = try Self.absHints(db)
      for (identity, hint) in try Self.rssHints(db) { hints[identity] = hint }
      return hints
    }
  }

  private static func absHints(_ db: Database) throws -> [AdSkipEpisodeIdentity: AdSkipOvernightHint] {
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT download.accountId AS accountId,
               item.serverItemId AS serverItemId,
               podcastEpisode.serverEpisodeId AS serverEpisodeId,
               podcastEpisode.publishedAt AS publishedAt,
               progress.currentTime AS currentTime,
               progress.isFinished AS isFinished,
               COALESCE(progress.lastListenedAt, progress.serverUpdatedAt) AS playedAt
        FROM download
        JOIN item ON item.id = download.itemId
        JOIN podcastEpisode ON podcastEpisode.id = download.podcastEpisodeId
        LEFT JOIN mediaProgress AS progress
          ON progress.accountId = download.accountId AND progress.itemId = download.itemId
          AND progress.podcastEpisodeId = download.podcastEpisodeId
        WHERE download.podcastEpisodeId IS NOT NULL AND download.state = 'completed'
        """)
    var hints: [AdSkipEpisodeIdentity: AdSkipOvernightHint] = [:]
    for row in rows {
      let identity = AdSkipEpisodeIdentity(
        source: .abs, accountId: row["accountId"], itemID: row["serverItemId"],
        episodeID: row["serverEpisodeId"])
      let finished = (row["isFinished"] as Bool?) ?? false
      let position = (row["currentTime"] as Double?) ?? 0
      hints[identity] = AdSkipOvernightHint(
        isInProgress: position > 0 && finished == false, isFinished: finished,
        lastPlayedAt: row["playedAt"], publishedAt: row["publishedAt"])
    }
    return hints
  }

  private static func rssHints(_ db: Database) throws -> [AdSkipEpisodeIdentity: AdSkipOvernightHint] {
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT episode.feedId AS feedId,
               episode.identityKey AS identityKey,
               episode.publishedAt AS publishedAt,
               state.position AS position,
               state.finished AS finished,
               state.updatedAt AS updatedAt
        FROM rssDownload AS download
        JOIN rssEpisode AS episode ON episode.id = download.episodeId
        LEFT JOIN rssEpisodeState AS state ON state.episodeId = episode.id
        WHERE download.state = 'completed'
        """)
    var hints: [AdSkipEpisodeIdentity: AdSkipOvernightHint] = [:]
    for row in rows {
      let feedId: Int64 = row["feedId"]
      guard let itemID = PodcastSourceIdentity.rss(feedId: feedId)?.itemId else { continue }
      let identity = AdSkipEpisodeIdentity(
        source: .rss, accountId: nil, itemID: itemID, episodeID: row["identityKey"])
      let finished = (row["finished"] as Bool?) ?? false
      let position = (row["position"] as Double?) ?? 0
      let started = position > 0 && finished == false
      hints[identity] = AdSkipOvernightHint(
        isInProgress: started, isFinished: finished,
        lastPlayedAt: started ? row["updatedAt"] : nil, publishedAt: row["publishedAt"])
    }
    return hints
  }
}
