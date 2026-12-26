import AppModel
import Persistence
import TestSupport
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct LibrarySearchSeedTests {
  @Test func voiceQueryStaysLocalThroughPagingFiltersAndEditsUntilSubmit() async {
    let reading = FakeSearchReading()
    let sync = FakeSyncCoordinating()
    sync.stubSearch(.success([]))
    let clock = FakeSearchClock()
    let model = SearchModel(
      library: FakeLibraryReading(), searchReading: reading, sync: sync, clock: clock,
      defaults: FakeBrowseFilterDefaults())
    model.updateQuery("earlier")
    await clock.advance()
    await waitUntil { model.state == .empty }
    let row = SearchResultRow(kind: .book, entityID: "book", title: "Wind", libraryID: "lib")
    await reading.stubItems(.success(SearchPage(rows: [row], hasMore: true)))
    model.seedLocalSearch("Wind")
    await waitUntil { model.state != .searching }
    guard case .results(_, .localOnly) = model.state else {
      Issue.record("Expected local voice search")
      return
    }
    await reading.stubItems(.success(SearchPage(rows: [], hasMore: false)))
    await model.loadMore(section: .book)
    #expect(await reading.itemsQueries() == ["earlier", "Wind", "Wind"])
    model.updateDownloadedOnly(true)
    await waitUntil { model.state == .empty }
    model.updateQuery("Windy")
    await clock.advance()
    await waitUntil { await reading.itemsQueries().last == "Windy" }
    await waitUntil { model.state == .empty }
    #expect(sync.recordedSearches.map(\.query) == ["earlier"])
    model.submitSearch()
    await waitUntil { sync.recordedSearches.count == 2 }
    #expect(sync.recordedSearches.map(\.query) == ["earlier", "Windy"])
  }

  @Test func rejectsLinkSeedsAndUsesLocalCloseMatches() async {
    let reading = FakeSearchReading()
    let sync = FakeSyncCoordinating()
    let model = SearchModel(
      library: FakeLibraryReading(), searchReading: reading, sync: sync, clock: FakeSearchClock(),
      defaults: FakeBrowseFilterDefaults())
    model.seedLocalSearch("https://example.test/private")
    #expect(model.query.isEmpty)
    let row = SearchResultRow(kind: .book, entityID: "book", title: "Wind", libraryID: "lib")
    await reading.stubCloseMatchItems(.success(SearchPage(rows: [row], hasMore: false)))
    model.seedLocalSearch("Wimd")
    await waitUntil { model.state != .searching }
    guard case .closeMatches(_, .localOnly) = model.state else {
      Issue.record("Expected local close matches")
      return
    }
    #expect(sync.recordedSearches.isEmpty)
  }
}
