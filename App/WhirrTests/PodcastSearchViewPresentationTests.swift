import AppModel
import Foundation
import Persistence
import PodcastFeeds
import Testing
import UIKit

@testable import Whirr

/// The podcasts-only Search tab's state-to-screen mapping and row text.
@Suite("Podcast search view presentation")
struct PodcastSearchViewPresentationTests {
  private static let episode = RSSSearchEpisode(
    itemID: "rss:7", episodeID: "e1", title: "Pilot", showTitle: "The Show",
    publishedAt: nil, durationSeconds: 2_700)

  @MainActor @Test func eachGenreHasItsOwnAvailableSymbol() {
    let symbols = AddFeedModel.browseGenres.map { PodcastGenreStyle($0).symbol }
    #expect(Set(symbols).count == symbols.count)
    for symbol in symbols {
      #expect(symbol != "mic")
      #expect(UIImage(systemName: symbol) != nil)
    }
  }

  @Test func keepLinkDraftsOutOfLocalQuery() {
    for draft in ["https://example.org/rss?token=private", "feed://example.org/rss", "see https://example.org"] {
      #expect(PodcastSearchViewPresentation.localQuery(draft).isEmpty)
    }
    #expect(PodcastSearchViewPresentation.localQuery("History: Rome") == "History: Rome")
  }

  @Test("an episode line names its show and length, and skips a missing date")
  func episodeLine() {
    #expect(PodcastSearchViewPresentation.episodeDetail(Self.episode) == "The Show · 45m")
  }
}
