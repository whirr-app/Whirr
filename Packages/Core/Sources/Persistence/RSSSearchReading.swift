import Foundation

/// One page of a search, `hasMore` true when another page follows at `offset + rows.count`.
public struct RSSSearchPage<Row: Sendable & Equatable>: Sendable, Equatable {
  public let rows: [Row]
  public let hasMore: Bool

  public init(rows: [Row], hasMore: Bool) {
    self.rows = rows
    self.hasMore = hasMore
  }

  public static var empty: Self { Self(rows: [], hasMore: false) }
}

/// An episode that matched, with the parent-show context a row draws. `itemID` is the show's
/// serialized `rss:<feedId>` identity and `episodeID` the episode's `identityKey`, the pair every
/// other RSS episode row (`HomePodcastEpisode`) carries for playback and navigation.
public struct RSSSearchEpisode: Sendable, Equatable, Identifiable {
  /// Episode ids are only unique within their show.
  public var id: String { "\(itemID)/\(episodeID)" }
  public let itemID: String
  public let episodeID: String
  public let title: String
  public let showTitle: String
  public let publishedAt: Date?
  public let durationSeconds: Double?
  /// The show's image.
  public let artworkURL: URL?
  public let artworkFeedURL: URL?
  /// The episode's own declared image, when it differs from the show's.
  public let episodeArtworkURL: URL?

  public init(
    itemID: String, episodeID: String, title: String, showTitle: String, publishedAt: Date?,
    durationSeconds: Double?, artworkURL: URL? = nil, artworkFeedURL: URL? = nil,
    episodeArtworkURL: URL? = nil
  ) {
    self.itemID = itemID
    self.episodeID = episodeID
    self.title = title
    self.showTitle = showTitle
    self.publishedAt = publishedAt
    self.durationSeconds = durationSeconds
    self.artworkURL = artworkURL
    self.artworkFeedURL = artworkFeedURL
    self.episodeArtworkURL = episodeArtworkURL
  }
}

/// A local search over the followed RSS shows and their episodes. Every `rssFeed` row is a
/// followed show. A query matches when every one of its canonical fragments is in a show's title
/// or author, or an episode's title or one-line synopsis. A blank query matches nothing.
public protocol RSSSearchReading: Sendable {
  /// Shows in title order. Rows are the `ItemSummary` projection the show grid uses, so they
  /// navigate with `PodcastNavigationPresentation.route(item:)`.
  func searchShows(query: String, limit: Int, offset: Int) async throws -> RSSSearchPage<ItemSummary>
  /// Episodes, newest first.
  func searchEpisodes(query: String, limit: Int, offset: Int) async throws
    -> RSSSearchPage<RSSSearchEpisode>
}

/// Finds nothing: compositions with no database of RSS shows.
public struct NoOpRSSSearchReading: RSSSearchReading, Sendable {
  public init() {}

  public func searchShows(query: String, limit: Int, offset: Int) async throws
    -> RSSSearchPage<ItemSummary>
  { .empty }

  public func searchEpisodes(query: String, limit: Int, offset: Int) async throws
    -> RSSSearchPage<RSSSearchEpisode>
  { .empty }
}
