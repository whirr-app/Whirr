import Foundation
import GRDB

public enum FinishedWindow {
  public static let duration: TimeInterval = 30 * 24 * 60 * 60
  public static let previewCount = 8

  /// Inputs are newest first within each source. Keep stable order for simultaneous bulk marks.
  static func balanced(books: [SavedShelfItem], episodes: [SavedShelfItem]) -> [SavedShelfItem] {
    let bookCount = max(5, previewCount - episodes.count)
    let episodeCount = max(3, previewCount - books.count)
    return (Array(books.prefix(bookCount)) + episodes.prefix(episodeCount))
      .sorted { $0.activityDate > $1.activityDate }
  }
}

public protocol RecentlyFinishedReading: Sendable {
  /// A nil limit requests the balanced Home preview. A list requests its full visible prefix.
  func observeFinished(filter: ItemMediaCategory?, includeRSS: Bool, limit: Int?)
    -> AsyncStream<[SavedShelfItem]>
}

extension DefaultSavedShelfReading: RecentlyFinishedReading {
  public func observeFinished(filter: ItemMediaCategory?, includeRSS: Bool, limit: Int?)
    -> AsyncStream<[SavedShelfItem]>
  {
    // Standalone mode has no account; its followed shows still finish episodes.
    guard accountId != nil || includeRSS else {
      return AsyncStream {
        $0.yield([])
        $0.finish()
      }
    }
    return ObservationBridge.stream(
      in: database.dbWriter,
      observation: ValueObservation.tracking { db in
        try Self.finished(db, account: accountId, filter: filter, includeRSS: includeRSS, limit: limit, now: Date())
      }.removeDuplicates())
  }

  static func finished(
    _ db: Database, account: Int64?, filter: ItemMediaCategory?, includeRSS: Bool,
    limit: Int?, now: Date
  ) throws -> [SavedShelfItem] {
    let cutoff = now.addingTimeInterval(-FinishedWindow.duration)
    func fetch(books: Bool, episodes: Bool) throws -> [SavedShelfItem] {
      // Use the same identity and artwork projection as the mixed Saved shelf. No saved
      // membership is required. Check eligibility before LIMIT, including both paired formats.
      let rows = try Row.fetchAll(
        db,
        sql: """
          \(mixedColumns)
          FROM (
            SELECT p.id, p.accountId, p.itemId, p.podcastEpisodeId, NULL AS rssEpisodeId,
                   p.finishedAt AS savedAt, NULL AS subjectTitle, NULL AS contextTitle
            FROM mediaProgress p
            WHERE p.accountId = ? AND p.isFinished = 1 AND p.finishedAt > ? AND p.finishedAt <= ?
              AND ((? AND p.podcastEpisodeId IS NULL) OR (? AND p.podcastEpisodeId IS NOT NULL))
            UNION ALL
            SELECT -s.episodeId, NULL, NULL, NULL, s.episodeId, s.finishedAt, NULL, NULL
            FROM rssEpisodeState s
            WHERE ? AND s.finished = 1 AND s.finishedAt > ? AND s.finishedAt <= ?
          ) AS saved
          \(mixedJoins)
          LEFT JOIN library ON library.id = item.libraryId AND library.accountId = item.accountId
          LEFT JOIN rssDownload ON rssDownload.episodeId = rssEpisode.id
          WHERE (rssFeed.id IS NOT NULL AND (rssEpisode.lastSeenGeneration = rssFeed.refreshGeneration
            OR (rssEpisode.retained = 1 AND rssDownload.state = 'completed')))
            OR (\(ItemVisibilityPredicate.sql) AND (\(ItemFilterCategoryPredicate.sql(filter)))
                AND ((saved.podcastEpisodeId IS NULL AND item.mediaKind != 'podcast')
                  OR (episode.id IS NOT NULL AND episode.softDeleted = 0 AND item.mediaKind = 'podcast')))
          ORDER BY saved.savedAt DESC, (saved.podcastEpisodeId IS NULL AND saved.rssEpisodeId IS NULL) DESC,
                   saved.id DESC LIMIT ?
          """,
        arguments: [
          account, cutoff, now, books, episodes, episodes && includeRSS, cutoff, now,
          limit ?? FinishedWindow.previewCount,
        ])
      return rows.compactMap { makeItem($0, includesRetained: true) }
    }
    if filter == nil && limit == nil {
      return try FinishedWindow.balanced(
        books: fetch(books: true, episodes: false),
        episodes: fetch(books: false, episodes: true))
    }
    return try fetch(books: filter != .podcast, episodes: filter == nil || filter == .podcast)
  }
}
