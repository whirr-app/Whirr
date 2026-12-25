import Foundation
import Persistence
import TestSupport
import Testing

@testable import AppModel

@Suite(.timeLimit(.minutes(1))) struct PodcastSearchModelTests {
  @MainActor
  private func makeModel(
    reading: FakeRSSSearchReading = FakeRSSSearchReading(),
    clock: FakeSearchClock = FakeSearchClock(),
    pageSize: Int = 25
  ) -> PodcastSearchModel {
    PodcastSearchModel(
      reading: reading, clock: clock, minimumQueryLength: 2,
      episodePageSize: pageSize)
  }

  // MARK: - Debounce and length

  @MainActor
  @Test("a query below the minimum length reads nothing and clearing returns to idle")
  func tooShortAndIdle() async {
    let reading = FakeRSSSearchReading()
    let model = makeModel(reading: reading)

    model.updateQuery("a")
    #expect(model.state == .queryTooShort)
    model.updateQuery("  ")
    #expect(model.state == .idle)
    #expect(reading.recorder.calls.isEmpty)
  }

  @MainActor
  @Test("link-shaped text reads nothing, so a mirrored feed address never reaches a query")
  func linkShapedTextReadsNothing() async {
    let reading = FakeRSSSearchReading()
    let clock = FakeSearchClock()
    let model = makeModel(reading: reading, clock: clock)

    model.updateQuery("https://feeds.example.com/show.rss?token=secret")

    #expect(model.state == .idle)
    #expect(clock.pendingSleepCount == 0)
    #expect(reading.recorder.calls.isEmpty)
  }

  @MainActor
  @Test("the read waits for the debounce, then shows and episodes appear")
  func debouncedSearch() async {
    let reading = FakeRSSSearchReading()
    reading.setShows([Self.show("rss:1", "Space Talk")], for: "space")
    reading.setEpisodes([Self.episode("e1")], for: "space")
    let clock = FakeSearchClock()
    let model = makeModel(reading: reading, clock: clock)

    model.updateQuery("space")
    #expect(model.state == .searching)
    await waitUntil { clock.pendingSleepCount == 1 }
    #expect(reading.recorder.calls.isEmpty)

    await clock.advance()
    await waitUntil { model.state != .searching }

    #expect(model.state == .results(shows: [Self.show("rss:1", "Space Talk")], episodes: [Self.episode("e1")]))
  }

  @MainActor
  @Test("a query that matches nothing settles as empty")
  func emptyResults() async {
    let clock = FakeSearchClock()
    clock.resumeImmediately()
    let model = makeModel(clock: clock)

    model.updateQuery("nothing")
    await waitUntil { model.state != .searching }

    #expect(model.state == .empty)
  }

  @MainActor
  @Test("typing again inside the debounce window cancels the earlier read")
  func supersededDebounce() async {
    let reading = FakeRSSSearchReading()
    let clock = FakeSearchClock()
    let model = makeModel(reading: reading, clock: clock)

    model.updateQuery("sp")
    model.updateQuery("spa")
    await clock.advance()
    await waitUntil { reading.recorder.calls.contains(.shows(query: "spa", limit: 50, offset: 0)) }

    #expect(reading.recorder.calls.contains { $0 == .shows(query: "sp", limit: 50, offset: 0) } == false)
  }

  // MARK: - Stale generations

  @MainActor
  @Test("a late answer to an older query never overwrites the newer query's results")
  func staleGenerationIgnored() async {
    let reading = FakeRSSSearchReading()
    reading.setEpisodes([Self.episode("stale")], for: "old")
    reading.setEpisodes([Self.episode("fresh")], for: "new")
    reading.hold(query: "old")
    let clock = FakeSearchClock()
    clock.resumeImmediately()
    let model = makeModel(reading: reading, clock: clock)

    model.updateQuery("old")
    await reading.waitUntilParked(query: "old")
    model.updateQuery("new")
    await waitUntil { model.state == .results(shows: [], episodes: [Self.episode("fresh")]) }

    reading.release(query: "old")
    // A barrier: the stale call has returned once its recorder entry exists and the main actor
    // has had a turn.
    await Task.yield()
    await Task.yield()

    #expect(model.state == .results(shows: [], episodes: [Self.episode("fresh")]))
    #expect(model.query == "new")
  }

  // MARK: - Paging

  @MainActor
  @Test("loadMoreEpisodes appends the next page and stops when there is no more")
  func pagingEpisodes() async {
    let reading = FakeRSSSearchReading()
    reading.setEpisodes((0..<5).map { Self.episode("e\($0)") }, for: "match")
    let clock = FakeSearchClock()
    clock.resumeImmediately()
    let model = makeModel(reading: reading, clock: clock, pageSize: 3)

    model.updateQuery("match")
    await waitUntil { model.state != .searching }
    #expect(model.hasMoreEpisodes)

    model.loadMoreEpisodes()
    await waitUntil { model.hasMoreEpisodes == false }

    guard case .results(_, let episodes) = model.state else {
      Issue.record("expected results")
      return
    }
    #expect(episodes.map(\.episodeID) == ["e0", "e1", "e2", "e3", "e4"])
    #expect(reading.recorder.calls.contains(.episodes(query: "match", limit: 3, offset: 3)))
    #expect(model.isLoadingMoreEpisodes == false)
  }

  @MainActor
  @Test func localFailureRetainsSuccessfulGroupAndPagingCanRetry() async {
    let clock = FakeSearchClock()
    clock.resumeImmediately()
    let model = PodcastSearchModel(reading: FailingSearch(), clock: clock)
    model.updateQuery("term")
    await waitUntil { model.state != .searching }
    #expect(model.showsFailed)
    #expect(!model.episodesFailed)
    model.loadMoreEpisodes()
    await waitUntil { model.pageFailed }
    #expect(!model.hasMoreEpisodes)
    #expect(model.state == .results(shows: [], episodes: [Self.episode("first")]))
    model.loadMoreEpisodes()
    await waitUntil { !model.isLoadingMoreEpisodes }
    #expect(!model.hasMoreEpisodes)
    #expect(!model.pageFailed)
    #expect(model.state == .results(shows: [], episodes: [Self.episode("first"), Self.episode("second")]))
  }

  private actor FailingSearch: RSSSearchReading {
    var failed = false
    func searchShows(query: String, limit: Int, offset: Int) throws -> RSSSearchPage<ItemSummary> {
      throw CancellationError()
    }
    func searchEpisodes(query: String, limit: Int, offset: Int) throws -> RSSSearchPage<RSSSearchEpisode> {
      if offset > 0 && !failed {
        failed = true
        throw CancellationError()
      }
      return RSSSearchPage(
        rows: [PodcastSearchModelTests.episode(offset == 0 ? "first" : "second")], hasMore: offset == 0)
    }
  }

  // MARK: - Fixtures

  private static func show(_ id: String, _ title: String) -> ItemSummary {
    ItemSummary(
      serverItemId: id, mediaKind: "podcast", title: title, author: nil, durationSeconds: nil)
  }

  private static func episode(_ id: String) -> RSSSearchEpisode {
    RSSSearchEpisode(
      itemID: "rss:1", episodeID: id, title: id, showTitle: "Show", publishedAt: nil,
      durationSeconds: nil)
  }
}
