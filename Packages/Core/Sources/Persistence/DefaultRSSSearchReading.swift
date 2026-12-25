import Foundation
import GRDB

/// `RSSSearchReading` over the app database. Shows use a canonicalising `LIKE` per fragment, the
/// shape of `SmartListEpisodesReading+Query`; a library holds few feeds, so the scan is cheap.
/// Episodes use the `rssEpisodeSearch` FTS5 index (`v116`), because a back catalogue runs to tens
/// of thousands of rows: each query token is a folded prefix term, all ANDed, as in
/// `DefaultSearchReading`.
public struct DefaultRSSSearchReading: RSSSearchReading, Sendable {
  private let database: AppDatabase

  public init(database: AppDatabase) { self.database = database }

  public func searchShows(query: String, limit: Int, offset: Int) async throws
    -> RSSSearchPage<ItemSummary>
  {
    let fragments = SearchLikePattern.fragments(query)
    guard fragments.isEmpty == false else { return .empty }
    let limit = max(limit, 1)
    let offset = max(offset, 0)
    return try await database.dbWriter.read { db in
      let (match, arguments) = Self.match(fragments, columns: ["feed.title", "feed.author"])
      let rows = try Row.fetchAll(
        db,
        sql: """
          SELECT \(RSSPodcastReading.showColumns)
          FROM rssFeed AS feed
          WHERE \(match)
          ORDER BY feed.title COLLATE NOCASE ASC, feed.id ASC
          LIMIT \(limit + 1) OFFSET \(offset)
          """,
        arguments: arguments)
      return Self.page(rows, limit: limit, map: RSSPodcastReading.makeShowSummary)
    }
  }

  public func searchEpisodes(query: String, limit: Int, offset: Int) async throws
    -> RSSSearchPage<RSSSearchEpisode>
  {
    let tokens = SearchQueryNormalizer.tokens(query)
    guard tokens.isEmpty == false else { return .empty }
    let limit = max(limit, 1)
    let offset = max(offset, 0)
    // Tokens hold no quote, `*` or operator (they split on every non-alphanumeric), so quoting
    // each as a prefix term cannot inject FTS5 syntax.
    let expression = tokens.map { "\"\($0)\"*" }.joined(separator: " AND ")
    return try await database.dbWriter.read { db in
      let rows = try Row.fetchAll(
        db,
        sql: """
          SELECT feed.id AS feedID, feed.title AS showTitle, feed.feedURL AS feedURL,
            feed.artworkURL AS artworkURL, episode.artworkURL AS episodeArtworkURL,
            episode.identityKey AS episodeID, episode.title AS episodeTitle,
            episode.publishedAt AS publishedAt, episode.durationSeconds AS durationSeconds
          FROM rssEpisode AS episode
          JOIN rssFeed AS feed ON feed.id = episode.feedId
          WHERE episode.id IN (
            SELECT rowid FROM rssEpisodeSearch WHERE rssEpisodeSearch MATCH :expression)
          ORDER BY episode.publishedAt IS NULL ASC, episode.publishedAt DESC, episode.id ASC
          LIMIT \(limit + 1) OFFSET \(offset)
          """,
        arguments: ["expression": expression])
      return Self.page(rows, limit: limit, map: Self.makeEpisode)
    }
  }

  // MARK: - Statement pieces

  /// Shows only. Every fragment must be in at least one of the columns.
  private static func match(_ fragments: [String], columns: [String]) -> (
    sql: String, arguments: StatementArguments
  ) {
    var values: [String: String] = [:]
    let clauses = fragments.enumerated().map { index, fragment in
      values["s\(index)"] = SearchLikePattern.contains(fragment)
      let any = columns.map { "searchCanonical(\($0)) LIKE :s\(index) ESCAPE '\\'" }
      return "(" + any.joined(separator: " OR ") + ")"
    }
    return (clauses.joined(separator: "\n  AND "), StatementArguments(values))
  }

  /// The statement fetched `limit + 1`; the extra row only says there is more.
  private static func page<Value: Sendable & Equatable>(
    _ rows: [Row], limit: Int, map: (Row) -> Value?
  ) -> RSSSearchPage<Value> {
    RSSSearchPage(rows: rows.prefix(limit).compactMap(map), hasMore: rows.count > limit)
  }

  private static func makeEpisode(_ row: Row) -> RSSSearchEpisode? {
    let feedID: Int64 = row["feedID"]
    guard let itemID = PodcastSourceIdentity.rss(feedId: feedID)?.itemId else { return nil }
    return RSSSearchEpisode(
      itemID: itemID,
      episodeID: row["episodeID"],
      title: (row["episodeTitle"] as String?) ?? "",
      showTitle: (row["showTitle"] as String?) ?? "",
      publishedAt: row["publishedAt"],
      durationSeconds: row["durationSeconds"],
      artworkURL: (row["artworkURL"] as String?).flatMap(URL.init(string:)),
      artworkFeedURL: (row["feedURL"] as String?).flatMap(URL.init(string:)),
      episodeArtworkURL: (row["episodeArtworkURL"] as String?).flatMap(URL.init(string:)))
  }
}
