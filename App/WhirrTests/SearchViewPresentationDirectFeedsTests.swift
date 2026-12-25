import AppModel
import Foundation
import Persistence
import Testing

@testable import Whirr

/// Followed direct feeds in the connected Search: when their sections draw, and which server
/// states still show a list because a feed matched.
@Suite("Search direct feeds presentation")
struct SearchViewPresentationDirectFeedsTests {
  private static let show = ItemSummary(
    serverItemId: "rss:7", mediaKind: "podcast", title: "The Show", author: "Host",
    durationSeconds: nil, category: .podcast, serverUpdatedAt: nil)
  private static let episode = RSSSearchEpisode(
    itemID: "rss:7", episodeID: "e1", title: "Pilot", showTitle: "The Show",
    publishedAt: nil, durationSeconds: 2_700)

  @Test("matched shows and episodes draw; no match, no model or a non-result state draws none")
  func resultsDrawOnlyWhenMatched() {
    let state = PodcastSearchModel.State.results(shows: [Self.show], episodes: [Self.episode])
    #expect(
      SearchViewPresentation.directFeedResults(state, filtersActive: false)
        == SearchViewPresentation.DirectFeedResults(shows: [Self.show], episodes: [Self.episode]))
    #expect(SearchViewPresentation.directFeedResults(nil, filtersActive: false) == nil)
    for other in [PodcastSearchModel.State.idle, .queryTooShort, .searching, .empty] {
      #expect(SearchViewPresentation.directFeedResults(other, filtersActive: false) == nil)
    }
    #expect(
      SearchViewPresentation.directFeedResults(
        .results(shows: [], episodes: []), filtersActive: false) == nil)
  }

  @Test("an active library filter hides the direct-feed sections")
  func filtersHideDirectFeeds() {
    let state = PodcastSearchModel.State.results(shows: [Self.show], episodes: [])
    #expect(SearchViewPresentation.directFeedResults(state, filtersActive: true) == nil)
  }

  @Test("a server state with no rows still shows the list when a direct feed matched")
  func serverEmptyStatesShowDirectFeeds() {
    #expect(
      SearchViewPresentation.directFeedsOnlyResults(for: .empty, hasDirectFeeds: true)
        == SearchViewPresentation.ResultSet(sections: [], banner: nil))
    #expect(
      SearchViewPresentation.directFeedsOnlyResults(for: .searching, hasDirectFeeds: true)
        == SearchViewPresentation.ResultSet(sections: [], banner: nil))
    #expect(
      SearchViewPresentation.directFeedsOnlyResults(for: .emptyUnreachable, hasDirectFeeds: true)
        == SearchViewPresentation.ResultSet(sections: [], banner: SearchViewPresentation.directFeedsUnreachableBanner))
  }

  @Test("with no direct-feed match, or a state that has its own answer, nothing changes")
  func otherStatesUnchanged() {
    for state in [SearchModel.State.empty, .emptyUnreachable, .searching] {
      #expect(SearchViewPresentation.directFeedsOnlyResults(for: state, hasDirectFeeds: false) == nil)
    }
    for state in [
      SearchModel.State.idle, .queryTooShort, .link,
      .results(sections: [], completeness: .complete),
    ] {
      #expect(SearchViewPresentation.directFeedsOnlyResults(for: state, hasDirectFeeds: true) == nil)
    }
  }
}
