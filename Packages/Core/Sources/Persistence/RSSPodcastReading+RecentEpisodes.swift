import Foundation
import GRDB

extension RSSPodcastReading: PodcastShowActivityReading {
  /// Bounds sit in the episode join, so `index_rssEpisode_on_feed_publishedAt` serves a per-feed
  /// range and a playback write never rescans a feed's backlog. Unplayed matches the Library's
  /// full count: any stored position is a start.
  static let recentUnplayedSQL = """
    SELECT f.id, f.lastRefreshedAt,
           COUNT(CASE WHEN e.publishedAt <= :now THEN e.id END) AS recent,
           MIN(CASE WHEN e.publishedAt <= :now THEN e.publishedAt END) AS oldest,
           MIN(CASE WHEN e.publishedAt > :now THEN e.publishedAt END) AS upcoming
    FROM rssFeed f
    LEFT JOIN rssEpisode e ON e.feedId = f.id AND e.publishedAt > max(:lower, f.subscribedAt)
      AND e.lastSeenGeneration = f.refreshGeneration
      AND NOT EXISTS (SELECT 1 FROM rssEpisodeArchive a WHERE a.episodeId = e.id AND a.archivedAt IS NOT NULL)
      AND NOT EXISTS (
        SELECT 1 FROM rssEpisodeState s WHERE s.episodeId = e.id AND (s.finished != 0 OR s.position != 0))
    GROUP BY f.id
    """

  static func recentUnplayedArguments(_ window: RecentEpisodeWindow) -> StatementArguments {
    ["now": window.now, "lower": window.lowerBound]
  }

  /// A feed that has never refreshed successfully is absent. One whose latest attempt is still
  /// running or failed keeps its locally known count (B7): it is a valid lower bound.
  public func observeRecentUnplayedEpisodes(in window: RecentEpisodeWindow) -> AsyncStream<RecentEpisodeCounts> {
    ObservationBridge.stream(in: database.dbWriter, deduplication: .unchangedValuesSuppressed) { db in
      try Self.recentUnplayedCounts(db, window: window)
    }
  }

  static func recentUnplayedCounts(_ db: Database, window: RecentEpisodeWindow) throws -> RecentEpisodeCounts {
    let rows = try Row.fetchAll(db, sql: recentUnplayedSQL, arguments: recentUnplayedArguments(window))
    var result = RecentEpisodeCounts()
    for row in rows {
      guard row["lastRefreshedAt"] as Date? != nil,
        let item = PodcastSourceIdentity.rss(feedId: row["id"])?.itemId
      else { continue }
      result.counts[item] = row["recent"]
      result.includeBoundaries(oldest: row["oldest"], upcoming: row["upcoming"])
    }
    return result
  }
}
