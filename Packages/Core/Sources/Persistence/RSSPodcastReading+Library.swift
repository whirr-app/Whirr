import Foundation
import GRDB

extension RSSPodcastReading {
  public func observeLibraryActivity() -> AsyncStream<[String: NativePodcastShowsSnapshot.Activity]> {
    ObservationBridge.stream(in: database.dbWriter, deduplication: .unchangedValuesSuppressed) { db in
      // Match the show's Unplayed filter, including sub-minute starts. Count the full current
      // feed, excluding explicit archives and retained rows the publisher no longer lists.
      let rows = try Row.fetchAll(
        db,
        sql: """
          SELECT f.id, f.lastRefreshedAt, f.lastRefreshAttemptAt, COUNT(e.id) AS total,
                 COUNT(CASE WHEN a.archivedAt IS NULL AND COALESCE(s.finished, 0) = 0
                            AND COALESCE(s.position, 0) = 0 THEN e.id END) AS unplayed,
                 COUNT(CASE WHEN a.archivedAt IS NULL AND s.finished = 0
                            AND s.position > 0 THEN e.id END) AS inProgress
          FROM rssFeed f
          LEFT JOIN rssEpisode e ON e.feedId = f.id AND e.lastSeenGeneration = f.refreshGeneration
          LEFT JOIN rssEpisodeArchive a ON a.episodeId = e.id
          LEFT JOIN rssEpisodeState s ON s.episodeId = e.id
          GROUP BY f.id
          """)
      var result: [String: NativePodcastShowsSnapshot.Activity] = [:]
      for row in rows {
        guard let item = PodcastSourceIdentity.rss(feedId: row["id"])?.itemId else { continue }
        let success: Date? = row["lastRefreshedAt"]
        guard let success, (row["total"] as Int) > 0 else { continue }
        let unplayed: Int = row["unplayed"]
        let inProgress: Int = row["inProgress"]
        // A newer attempt doesn't invalidate local progress. Only "Caught up" needs a fresh feed.
        if unplayed == 0, inProgress == 0,
          let attempt = row["lastRefreshAttemptAt"] as Date?, attempt > success
        {
          result[item] = .unconfirmed
        } else {
          result[item] = .known(unplayed: unplayed, inProgress: inProgress)
        }
      }
      return result
    }
  }
}
