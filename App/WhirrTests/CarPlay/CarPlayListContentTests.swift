import ABSApi
import AppModel
import Foundation
import PlayerCore
import Testing

@testable import Whirr

/// What a car list shows, before any template exists.
@MainActor
@Suite struct CarPlayListContentTests {
  private static func snapshot(_ route: CarPlayBrowseRoute, _ rows: [CarPlayBrowseRow]?) -> CarPlayBrowseSnapshot {
    CarPlayBrowseSnapshot(generation: 1, route: route, content: rows.map { .rows($0) } ?? .loading)
  }

  @Test func loadingListSaysSoRatherThanLookingEmpty() {
    let content = CarPlayListContent.observed(Self.snapshot(.upNext, nil), maximumItemCount: 12)
    #expect(content == .loading)
    #expect(content.emptyTitle == "Loading")
  }

  @Test func emptyListUsesItsRoutesMessage() {
    let content = CarPlayListContent.observed(Self.snapshot(.upNext, []), maximumItemCount: 12)
    #expect(content.sections.isEmpty)
    #expect(content.emptyTitle == CarPlayBrowseRoute.upNext.emptyMessage)
  }

  @Test func leadingRowsStayWhileTheShelfLoadsOrIsEmpty() {
    let loading = CarPlayListContent.observed(
      Self.snapshot(.continueListening, nil), leading: [.resume], maximumItemCount: 12)
    let empty = CarPlayListContent.observed(
      Self.snapshot(.continueListening, []), leading: [.resume], maximumItemCount: 12)
    #expect(loading.sections.map(\.entries) == [[.resume]])
    #expect(empty.sections.map(\.entries) == [[.resume]])
    #expect(empty.emptyTitle == nil)
  }

  @Test func leadingRowsCountAgainstTheCarsLimit() {
    let rows = (1...10).map { CarPlayTestWorld.book("\($0)") }
    let content = CarPlayListContent.observed(
      Self.snapshot(.recentBooks, rows), leading: [.allBooks], header: "Recently Added", maximumItemCount: 6)

    #expect(content.sections.flatMap(\.entries).count == 6)
    #expect(content.rows == Array(rows.prefix(5)))
    #expect(content.sections.last?.header == CarPlayListContent.truncatedHeader)
  }

  @Test func wholeListKeepsItsOwnHeader() {
    let content = CarPlayListContent.observed(
      Self.snapshot(.recentBooks, [CarPlayTestWorld.book("a")]), leading: [.allBooks], header: "Recently Added",
      maximumItemCount: 6)
    #expect(content.sections.map(\.header) == [nil, "Recently Added"])
  }

  private static func shows(_ rows: [CarPlayBrowseRow]) async -> CarPlayPagedList {
    let list = CarPlayPagedList(route: .podcastShows) { _ in
      .page(CarPlayBrowsePage(generation: 1, route: .podcastShows, rows: rows, next: nil))
    }
    list.load()
    await list.settled()
    return list
  }

  @Test func podcastsLeadWithNewEpisodesThenTheShows() async {
    let episodes = (1...3).map { CarPlayTestWorld.episode("\($0)") }
    let shows = await Self.shows([CarPlayTestWorld.show("s")])

    let content = CarPlayListContent.podcasts(
      latest: Self.snapshot(.latestEpisodes, episodes), shows: shows, maximumItemCount: 12)

    #expect(content.sections.map(\.header) == ["New Episodes", "Your Shows"])
    #expect(content.rows == episodes + [CarPlayTestWorld.show("s")])
  }

  @Test func newEpisodesKeepToTheirShareSoTheShowsCanStillPage() async {
    let episodes = (1...10).map { CarPlayTestWorld.episode("\($0)") }
    let shows = await Self.shows((1...6).map { CarPlayTestWorld.show("\($0)") })

    let content = CarPlayListContent.podcasts(
      latest: Self.snapshot(.latestEpisodes, episodes), shows: shows, maximumItemCount: 12)

    let slots = CarPlayListContent.latestEpisodeSlots(maximumItemCount: 12)
    #expect(slots == 4)
    #expect(content.sections.map(\.entries.count) == [4, 6])
    #expect(content.sections.last?.header == "Your Shows")
    // A full page of shows and both page controls fit in what the episodes leave.
    #expect(CarPlayListLayout.pageSize(maximumItemCount: 12 - slots, productLimit: 100) == 6)
  }

  @Test func podcastsWithNothingNewAreJustTheShowsAndWithNoShowsJustTheEpisodes() async {
    let shows = await Self.shows([CarPlayTestWorld.show("s")])
    let none = await Self.shows([])

    let onlyShows = CarPlayListContent.podcasts(
      latest: Self.snapshot(.latestEpisodes, []), shows: shows, maximumItemCount: 12)
    let onlyEpisodes = CarPlayListContent.podcasts(
      latest: Self.snapshot(.latestEpisodes, [CarPlayTestWorld.episode("e")]), shows: none, maximumItemCount: 12)
    let nothing = CarPlayListContent.podcasts(
      latest: Self.snapshot(.latestEpisodes, []), shows: none, maximumItemCount: 12)

    #expect(onlyShows == .paged(shows, maximumItemCount: 12))
    #expect(onlyEpisodes.sections.map(\.header) == ["New Episodes"])
    #expect(onlyEpisodes.emptyTitle == nil)
    #expect(nothing.emptyTitle == CarPlayBrowseRoute.podcastShows.emptyMessage)
  }

  // MARK: - Smart lists

  @Test(arguments: [(6, 1, 1), (12, 2, 2), (24, 4, 4)])
  func listsShareNewEpisodesSlotsSoTheShowsCanStillPage(maximum: Int, lists: Int, episodes: Int) async {
    let listRows = (1...8).map { CarPlayTestWorld.smartList(Int64($0)) }
    let episodeRows = (1...10).map { CarPlayTestWorld.episode("\($0)") }
    // The shows are read a page at a time, sized from what the leading slots leave.
    let capacity = maximum - CarPlayListContent.latestEpisodeSlots(maximumItemCount: maximum)
    let pageSize = CarPlayListLayout.pageSize(maximumItemCount: capacity, productLimit: 100)
    let shows = await Self.shows((1...(pageSize ?? capacity)).map { CarPlayTestWorld.show("\($0)") })

    let content = CarPlayListContent.podcasts(
      lists: listRows, latest: Self.snapshot(.latestEpisodes, episodeRows), shows: shows, maximumItemCount: maximum)

    #expect(content.sections.map(\.header) == ["Smart Lists", "New Episodes", "Your Shows"])
    #expect(content.sections.map(\.entries.count) == [lists, episodes, pageSize ?? capacity])
    // Where the car pages at all, a full page of shows and both controls still fit.
    if let pageSize { #expect(lists + episodes + pageSize + 2 <= maximum) }
    #expect((pageSize == nil) == (maximum == 6))
  }

  @Test func eitherHalfTakesTheWholeBudgetWhenTheOtherIsEmpty() {
    #expect(CarPlayListContent.smartListSlots(leadingSlots: 4, listCount: 6, episodeCount: 0) == (4, 0))
    #expect(CarPlayListContent.smartListSlots(leadingSlots: 4, listCount: 0, episodeCount: 6) == (0, 4))
    #expect(CarPlayListContent.smartListSlots(leadingSlots: 4, listCount: 1, episodeCount: 6) == (1, 3))
    #expect(CarPlayListContent.smartListSlots(leadingSlots: 4, listCount: 6, episodeCount: 1) == (3, 1))
    #expect(CarPlayListContent.smartListSlots(leadingSlots: 0, listCount: 6, episodeCount: 6) == (0, 0))
  }

  @Test func listsWithNothingNewKeepTheShowsHeader() async {
    let shows = await Self.shows([CarPlayTestWorld.show("s")])

    let content = CarPlayListContent.podcasts(
      lists: [CarPlayTestWorld.smartList(1)], latest: Self.snapshot(.latestEpisodes, []), shows: shows,
      maximumItemCount: 12)

    #expect(content.sections.map(\.header) == ["Smart Lists", "Your Shows"])
  }

  @Test func aListScreenLeadsWithPlayAndSaysWhenThereIsMore() {
    let rows = (1...20).map { CarPlayTestWorld.listEpisode("\($0)", listID: 7) }
    let whole = CarPlayBrowseSnapshot(generation: 1, route: .smartList(id: 7), content: .rows(Array(rows.prefix(3))))
    let partial = CarPlayBrowseSnapshot(
      generation: 1, route: .smartList(id: 7), content: .rows(Array(rows.prefix(3))), isPartial: true)

    let content = CarPlayListContent.smartList(id: 7, .list(name: "Commute", snapshot: whole), maximumItemCount: 12)
    let long = CarPlayListContent.smartList(
      id: 7, .list(name: "Commute", snapshot: .init(generation: 1, route: .smartList(id: 7), content: .rows(rows))),
      maximumItemCount: 12)
    let more = CarPlayListContent.smartList(id: 7, .list(name: "Commute", snapshot: partial), maximumItemCount: 12)

    #expect(content.sections.map(\.entries.first) == [.playList(listID: 7, name: "Commute"), .row(rows[0])])
    #expect(content.sections.map(\.header) == [nil, nil])
    #expect(long.sections.flatMap(\.entries).count == 12)
    #expect(long.sections.last?.header == CarPlayListContent.truncatedHeader)
    #expect(more.sections.last?.header == CarPlayListContent.truncatedHeader)
  }

  @Test func aListScreenWaitsEmptiesAndLeaves() {
    let empty = CarPlayBrowseSnapshot(generation: 1, route: .smartList(id: 7), content: .rows([]))

    #expect(CarPlayListContent.smartList(id: 7, .loading, maximumItemCount: 12) == .loading)
    #expect(CarPlayListContent.smartList(id: 7, .list(name: "C", snapshot: nil), maximumItemCount: 12) == .loading)
    #expect(
      CarPlayListContent.smartList(id: 7, .list(name: "C", snapshot: empty), maximumItemCount: 12).emptyTitle
        == "No episodes")
    #expect(
      CarPlayListContent.smartList(id: 7, .gone, maximumItemCount: 12).emptyTitle
        == "This list is no longer available")
  }

  @Test(arguments: [6, 12, 24])
  func upNextLeadsWithTheRunAndItsStopThenTheQueue(maximum: Int) {
    let run = CarPlayListContent.RunSection(
      SmartListRunModel.ActiveRun(
        listID: 7, listName: "Commute",
        upcoming: (1...3).map { .init(itemID: "show", episodeID: "\($0)", title: "E\($0)", showTitle: "Show") }))
    let queue = (1...30).map { CarPlayTestWorld.episode("q\($0)") }

    let content = CarPlayListContent.upNext(
      run: run, queue: Self.snapshot(.upNext, queue), maximumItemCount: maximum)

    #expect(content.sections.first?.header == "Playing from Commute")
    #expect(content.sections.first?.entries.last == .stopRun(name: "Commute"))
    #expect(run.rows.map(\.listID) == [7, 7, 7])
    #expect(run.rows.allSatisfy { $0.id.hasPrefix("run|7|") && $0.identity != nil })
    #expect(content.sections.flatMap(\.entries).count == maximum)
    #expect(content.sections.last?.header == CarPlayListContent.truncatedHeader)
  }

  @Test func upNextWithoutARunIsUnchangedAndWithOnlyARunIsNotEmpty() {
    let queue = Self.snapshot(.upNext, [CarPlayTestWorld.episode("q")])
    let run = CarPlayListContent.RunSection(listID: 7, name: "Commute", rows: [])

    #expect(
      CarPlayListContent.upNext(run: nil, queue: queue, maximumItemCount: 12)
        == .observed(queue, maximumItemCount: 12))
    let onlyRun = CarPlayListContent.upNext(run: run, queue: Self.snapshot(.upNext, []), maximumItemCount: 12)
    #expect(onlyRun.sections.map(\.entries) == [[.stopRun(name: "Commute")]])
    #expect(onlyRun.emptyTitle == nil)
    let both = CarPlayListContent.upNext(run: run, queue: queue, maximumItemCount: 12)
    #expect(both.sections.map(\.header) == ["Playing from Commute", "Up Next"])
  }

  @Test func chaptersBeyondTheLimitKeepAWindowAroundTheCurrentOne() throws {
    let chapters = (0..<20).map {
      PlaybackChapter(title: "C\($0)", start: Double($0) * 10, end: Double($0 + 1) * 10)
    }
    let item = PlayerItem(
      id: "book", episodeID: nil,
      timeline: try PlaybackTimeline(tracks: [PlaybackTrack(index: 0, duration: 200)]),
      chapters: PlaybackChapterMap(chapters: chapters))
    func window(at position: Double) throws -> [Int] {
      let state = PlayerState(phase: .playing, item: item, currentTrackIndex: 0, globalPosition: position, rate: 1)
      let list = CarPlayNowPlayingControls(state: state, effectiveRate: 1, presets: [1], generation: 1).chapters
      let content = CarPlayListContent.chapters(list, maximumItemCount: 6)
      #expect(content.sections.first?.header == CarPlayListContent.truncatedHeader)
      return content.sections.flatMap(\.entries).compactMap { if case .chapter(let row) = $0 { row.id } else { nil } }
    }

    #expect(try window(at: 5) == Array(0..<6))
    #expect(try window(at: 105) == Array(7..<13))
    #expect(try window(at: 195) == Array(14..<20))
  }

  @Test func noChaptersIsAnEmptyListNotACrash() {
    #expect(CarPlayListContent.chapters(nil, maximumItemCount: 6).emptyTitle == "No chapters")
  }

  // MARK: - Artwork keys

  private static let server = ArtworkSource.audiobookshelf(ArtworkAccountScope("server"))

  private static func key(_ reference: CarPlayArtworkReference, pixelSize: Int = 90) -> CarPlayArtworkKey {
    CarPlayArtworkKey(generation: 1, reference: reference, pixelSize: pixelSize, isDark: false)
  }

  @Test func rowWithoutArtworkHasNoPipelineKey() {
    #expect(CarPlayArtworkLoader.artworkKey(for: Self.key(.none), defaultSource: Self.server) == nil)
  }

  @Test func serverCoverIsAThumbnailOfTheSignedInServersItem() throws {
    let updated = Date(timeIntervalSince1970: 1_000)
    let key = try #require(
      CarPlayArtworkLoader.artworkKey(
        for: Self.key(.item(id: "book", updatedAt: updated), pixelSize: 180), defaultSource: Self.server))

    #expect(key.source == Self.server)
    #expect(key.itemID == "book")
    #expect(key.variant == .libraryThumbnail(pixelWidth: 180))
    #expect(key.revision == ArtworkRevision(serverUpdatedAt: updated))
  }

  @Test func serverCoverWithNoSignedInServerIsNotRequested() {
    let key = Self.key(.item(id: "book", updatedAt: nil))
    #expect(CarPlayArtworkLoader.artworkKey(for: key, defaultSource: nil) == nil)
  }
}
