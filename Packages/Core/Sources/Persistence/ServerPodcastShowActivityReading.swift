import Foundation
import GRDB

/// Recent unplayed releases per Audiobookshelf show for one account, from local rows only (B5).
///
/// A show's count is a lower bound: an unopened show knows only the episodes the recent shelf or
/// an expansion wrote. No completeness gate applies, because a new release marks a show's
/// catalogue stale until it is opened, so a gate would hide exactly the shows that just released.
public struct ServerPodcastShowActivityReading: PodcastShowActivityReading {
  let database: AppDatabase
  let accountId: Int64

  public init(database: AppDatabase, accountId: Int64) {
    self.database = database
    self.accountId = accountId
  }

  /// Bounds sit in the episode join, so `index_podcastEpisode_browse` serves a per-show range.
  /// Played follows show detail: any stored position or a finish, including a local write the
  /// server has not acknowledged yet. ABS has no archive.
  static let recentUnplayedSQL = """
    SELECT item.serverItemId AS show,
           COUNT(CASE WHEN e.publishedAt <= :now THEN e.id END) AS recent,
           MIN(CASE WHEN e.publishedAt <= :now THEN e.publishedAt END) AS oldest,
           MIN(CASE WHEN e.publishedAt > :now THEN e.publishedAt END) AS upcoming
    FROM item
    JOIN library ON library.id = item.libraryId AND library.accountId = item.accountId
    LEFT JOIN podcastEpisode e ON e.itemId = item.id AND e.softDeleted = 0 AND e.publishedAt > :lower
      AND e.accountId = item.accountId
      AND NOT EXISTS (
        SELECT 1 FROM mediaProgress p
        WHERE p.accountId = item.accountId AND p.podcastEpisodeId = e.id AND p.itemId = item.id
          AND (p.isFinished != 0 OR p.currentTime > 0))
    WHERE item.accountId = :account
      AND \(ItemVisibilityPredicate.sql)
      AND \(ItemCategoryPredicate.sql(.podcast))
      AND \(PodcastCatalogueVisibilityPredicate.sql)
    GROUP BY item.id
    """

  static func recentUnplayedArguments(accountId: Int64, window: RecentEpisodeWindow) -> StatementArguments {
    ["account": accountId, "now": window.now, "lower": window.lowerBound]
  }

  public func observeRecentUnplayedEpisodes(in window: RecentEpisodeWindow) -> AsyncStream<RecentEpisodeCounts> {
    ObservationBridge.stream(in: database.dbWriter, deduplication: .unchangedValuesSuppressed) { db in
      try Self.recentUnplayedCounts(db, accountId: accountId, window: window)
    }
  }

  static func recentUnplayedCounts(
    _ db: Database, accountId: Int64, window: RecentEpisodeWindow
  ) throws -> RecentEpisodeCounts {
    let rows = try Row.fetchAll(
      db, sql: recentUnplayedSQL, arguments: recentUnplayedArguments(accountId: accountId, window: window))
    var result = RecentEpisodeCounts()
    for row in rows {
      result.counts[row["show"]] = row["recent"]
      result.includeBoundaries(oldest: row["oldest"], upcoming: row["upcoming"])
    }
    return result
  }
}

/// Both sources' counts in one observation, so a grid that mixes server and followed shows gets
/// one consistent emission. Without an account it reads followed shows only.
public struct CombinedPodcastShowActivityReading: PodcastShowActivityReading {
  let database: AppDatabase
  let accountId: Int64?

  public init(database: AppDatabase, accountId: Int64?) {
    self.database = database
    self.accountId = accountId
  }

  public func observeRecentUnplayedEpisodes(in window: RecentEpisodeWindow) -> AsyncStream<RecentEpisodeCounts> {
    ObservationBridge.stream(in: database.dbWriter, deduplication: .unchangedValuesSuppressed) { db in
      var result = try RSSPodcastReading.recentUnplayedCounts(db, window: window)
      if let accountId {
        result.merge(
          try ServerPodcastShowActivityReading.recentUnplayedCounts(db, accountId: accountId, window: window))
      }
      return result
    }
  }
}
