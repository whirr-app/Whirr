import Foundation
import Persistence
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

/// A pasted feed address can carry a private token, so link-shaped input never leaves the field:
/// no server fan-out, no local read and no recent, whether it arrives by typing, a recent or a
/// programmatic search.
@Suite(.timeLimit(.minutes(1))) struct SearchModelLinkGuardTests {
  static let linkShapedInputs = [
    "https://feeds.example.com/show.rss?token=secret",
    "feed://feeds.example.com/show.rss",
    "Listen at https://example.com/rss?auth=abc",
    "example.com/private/feed?key=1",
  ]

  @MainActor
  private func makeModel(
    sync: FakeSyncCoordinating = FakeSyncCoordinating(),
    searchReading: FakeSearchReading = FakeSearchReading(),
    recents: FakeRecentSearchStoring = FakeRecentSearchStoring(),
    clock: FakeSearchClock = FakeSearchClock()
  ) -> SearchModel {
    SearchModel(
      library: FakeLibraryReading(), searchReading: searchReading, sync: sync,
      recentSearchStore: recents, clock: clock, defaults: FakeBrowseFilterDefaults())
  }

  @MainActor
  @Test("typing link-shaped text searches nothing and schedules no debounce", arguments: linkShapedInputs)
  func typedLinkSendsNothing(input: String) async {
    let sync = FakeSyncCoordinating()
    let clock = FakeSearchClock()
    let model = makeModel(sync: sync, clock: clock)

    model.updateQuery(input)

    #expect(model.state == .link)
    #expect(model.query == input)
    #expect(clock.pendingSleepCount == 0)
    #expect(sync.recordedSearches.isEmpty)
  }

  @MainActor
  @Test("an ordinary title with punctuation still searches")
  func punctuatedTitleStillSearches() async {
    let sync = FakeSyncCoordinating()
    let clock = FakeSearchClock()
    let model = makeModel(sync: sync, clock: clock)

    model.updateQuery("History: Rome")

    #expect(model.state != .link)
    await waitUntil { clock.pendingSleepCount == 1 }
  }

  @MainActor
  @Test("submitting a link records no recent")
  func submittedLinkIsNotRecorded() async {
    let recents = FakeRecentSearchStoring()
    let model = makeModel(recents: recents)

    model.updateQuery("https://feeds.example.com/show.rss?token=secret")
    model.submitSearch()

    #expect(await recents.recordedQueries().isEmpty)
  }

  @MainActor
  @Test("choosing a link-shaped recent searches nothing")
  func linkRecentSendsNothing() async {
    let sync = FakeSyncCoordinating()
    let model = makeModel(sync: sync)
    let recent = RecentSearchQuery(
      normalizedQuery: "https://example.com/rss?token=1",
      displayQuery: "https://example.com/rss?token=1", lastUsedAt: Date())

    model.selectRecent(recent)

    #expect(model.state == .link)
    #expect(sync.recordedSearches.isEmpty)
  }

  @MainActor
  @Test("stored link-shaped recents are hidden and purged; ordinary ones stay")
  func storedLinkRecentsArePurged() async throws {
    let recents = FakeRecentSearchStoring()
    try await recents.record(query: "dune")
    try await recents.record(query: "https://example.com/rss?token=1")

    let model = makeModel(recents: recents)

    await waitUntil { model.recents.map(\.displayQuery) == ["dune"] }
    await waitUntil { await recents.currentQueries() == ["dune"] }
  }
}

/// Title and author shapes measured against the guard: the first list must keep searching, the
/// second must be held back.
extension SearchModelLinkGuardTests {
  static let titleShapesThatSearch = [
    "AC/DC", "Either/Or", "Fahrenheit 9/11", "50/50", "J.R.R. Tolkien", "W.E.B. Du Bois",
    "Dr. No", "U.S.A.", "Amazon.com", "History: Rome", "S1:E2", "Hidden Brain 2.0?", "Node.js", "Mr.Robot?",
    "Node.js/Express", "Notes//Drafts",
    "Amazon.com/books", "What If?",
  ]
  static let titleShapesTreatedAsLinks = [
    "HTTPS://Feeds.Example.com/show", "itpc://example.com/rss", "www.example.com",
    "patreon.com/rss/show?auth=abc", "feeds.example.com?token=1",
  ]

  @Test("ordinary title and author shapes are not link-shaped", arguments: titleShapesThatSearch)
  func titleShapeSearches(text: String) {
    #expect(SearchModel.isLinkShaped(text) == false)
  }

  @Test("scheme, www and query-string addresses are held back as links", arguments: titleShapesTreatedAsLinks)
  func addressLikeTitleIsLink(text: String) {
    #expect(SearchModel.isLinkShaped(text))
  }
}
