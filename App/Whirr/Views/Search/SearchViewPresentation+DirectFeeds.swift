import AppModel
import Foundation
import Persistence

/// Followed direct (RSS) feeds in the connected Search. The server and the library projection
/// have no RSS rows, so they come from the graph's `PodcastSearchModel` (its local read only) and
/// draw as two sections after the server's.
extension SearchViewPresentation {
  /// Settings › Podcasts names these feeds the same way.
  static let directFeedsTitle = "Direct Feeds"
  static let directFeedEpisodesTitle = "Direct Feed Episodes"
  static let directFeedsUnreachableBanner =
    "Can’t reach the server. Showing matches from your direct feeds."

  struct DirectFeedResults: Equatable {
    let shows: [ItemSummary]
    let episodes: [RSSSearchEpisode]
  }

  /// What the direct-feed sections draw, or `nil` for none. Library filters are server-library
  /// facets a feed has no value for, so an active filter hides the sections rather than showing
  /// rows it did not narrow.
  static func directFeedResults(
    _ state: PodcastSearchModel.State?, filtersActive: Bool
  ) -> DirectFeedResults? {
    guard filtersActive == false, case .results(let shows, let episodes)? = state,
      shows.isEmpty == false || episodes.isEmpty == false
    else { return nil }
    return DirectFeedResults(shows: shows, episodes: episodes)
  }

  /// The list for a server state that has no rows of its own while a direct feed matched: the
  /// direct-feed sections alone. `nil` where the server state draws its own list or nothing at all.
  static func directFeedsOnlyResults(
    for state: SearchModel.State, hasDirectFeeds: Bool
  ) -> ResultSet? {
    guard hasDirectFeeds else { return nil }
    return switch state {
    case .searching, .empty: ResultSet(sections: [], banner: nil)
    case .emptyUnreachable: ResultSet(sections: [], banner: directFeedsUnreachableBanner)
    case .idle, .queryTooShort, .link, .results, .closeMatches: nil
    }
  }
}
