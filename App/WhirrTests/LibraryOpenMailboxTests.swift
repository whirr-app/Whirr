import AppModel
import Persistence
import TestSupport
import Testing

@testable import Whirr

@MainActor
@Suite struct LibraryOpenMailboxTests {
  @Test func waitsForMountAndConsumesOnlyOnce() {
    let mailbox = LibraryOpenMailbox()
    mailbox.post(.book("first"), for: mailbox.takeTicket())
    mailbox.post(.show("second"), for: mailbox.takeTicket())
    #expect(mailbox.take(mounted: false) == nil)
    #expect(mailbox.take(mounted: true) == .show("second"))
    #expect(mailbox.take(mounted: true) == nil)
    mailbox.post(.episode("show", "ep"), for: mailbox.takeTicket())
    mailbox.clear()
    #expect(mailbox.take(mounted: true) == nil)
  }

  @Test func refusesLinkShapedSeeds() {
    let mailbox = LibraryOpenMailbox()
    mailbox.post(.search("https://example.org/private"), for: mailbox.takeTicket())
    #expect(mailbox.take(mounted: true) == nil)
    mailbox.post(.search("The book"), for: mailbox.takeTicket())
    #expect(mailbox.take(mounted: true) == .search("The book"))
  }

  @Test func destinationsUseScopedRoutesAndDismissOverlays() {
    let navigation = NavigationModel(presentation: .shell)
    navigation.expandPlayer()
    navigation.presentSettings()
    func apply(_ request: LibraryOpenRequest) {
      request.apply(to: navigation, showsPodcastsTab: false) { _ in Issue.record("Unexpected search") }
    }
    apply(.book("book"))
    #expect(navigation[pathFor: .library] == [.itemDetail(itemID: "book")])
    #expect(navigation.playerPresentation == .collapsed)
    #expect(navigation.settingsPresentation == .dismissed)
    apply(.series("series", "lib", title: "Saga"))
    #expect(navigation[pathFor: .library] == [.series(id: "series", libraryID: "lib")])
    apply(.author("author", "lib", title: "Andrea Camilleri"))
    #expect(navigation[pathFor: .library] == [.author(id: "author", libraryID: "lib")])
    apply(.show("rss:7"))
    #expect(navigation[pathFor: .home] == [.podcastShow(itemID: "rss:7")])
    apply(.episode("rss:7", "ep"))
    #expect(navigation.presentedEpisode == .init(itemID: "rss:7", episodeID: "ep"))
    var query: String?
    LibraryOpenRequest.search("Dune").apply(to: navigation, showsPodcastsTab: true) { query = $0 }
    #expect(query == "Dune")
    #expect(navigation.presentedEpisode == nil)
    #expect(navigation.section == .search)
  }

  @Test func aLateReadNeverReplacesTheLatestOpen() {
    let mailbox = LibraryOpenMailbox()
    let first = mailbox.takeTicket()
    let second = mailbox.takeTicket()
    mailbox.post(.author("b", "lib", title: "B"), for: second)
    mailbox.post(.author("a", "lib", title: "A"), for: first)
    #expect(mailbox.take(mounted: true) == .author("b", "lib", title: "B"))

    let third = mailbox.takeTicket()
    let fourth = mailbox.takeTicket()
    mailbox.post(.book("c"), for: third)
    #expect(mailbox.take(mounted: true) == nil)
    mailbox.post(.book("d"), for: fourth)
    #expect(mailbox.take(mounted: true) == .book("d"))
  }

  @Test func anOpenStillReadingSurvivesTheLastOneBeingConsumed() {
    let mailbox = LibraryOpenMailbox()
    mailbox.post(.book("a"), for: mailbox.takeTicket())
    let next = mailbox.takeTicket()
    #expect(mailbox.take(mounted: true) == .book("a"))
    mailbox.post(.book("b"), for: next)
    #expect(mailbox.take(mounted: true) == .book("b"))
  }

  @Test(arguments: [
    (SpotlightLibraryEntry.Kind.book, LibraryOpenRequest.book("i")),
    (.ebook, .book("i")),
    (.show, .show("i")),
    (.episode, .episode("i", "ep")),
    (.author, .author("i", "lib", title: "Name")),
    (.series, .series("i", "lib", title: "Name")),
  ])
  func everyKindMapsToItsRequest(kind: SpotlightLibraryEntry.Kind, expected: LibraryOpenRequest) {
    let row = SpotlightLibraryEntry(kind: kind, title: "Name", itemID: "i", libraryID: "lib", episodeID: "ep")
    #expect(LibraryOpenRequest(row) == expected)
  }

  @Test(arguments: [SpotlightLibraryEntry.Kind.episode, .author, .series])
  func aRowMissingAnIdentifierOpensNothing(kind: SpotlightLibraryEntry.Kind) {
    #expect(LibraryOpenRequest(SpotlightLibraryEntry(kind: kind, title: "Name", itemID: "i")) == nil)
  }

  /// `Route` equality ignores seeds, so these read the seed out of the route.
  @Test func creatorRoutesCarryTheirTitleAndNoBooks() throws {
    let navigation = NavigationModel(presentation: .shell)
    func apply(_ request: LibraryOpenRequest) {
      request.apply(to: navigation, showsPodcastsTab: true) { _ in Issue.record("Unexpected search") }
    }
    apply(.author("a", "lib", title: "Andrea Camilleri"))
    guard case .author("a", "lib", let author?) = navigation[pathFor: .library].last else {
      Issue.record("No seeded author route")
      return
    }
    #expect(
      author
        == .init(entity: .init(kind: .author, entityID: "a", name: "Andrea Camilleri", libraryID: "lib")))
    apply(.series("s", "lib", title: "Inspector Montalbano"))
    guard case .series("s", "lib", let series?) = navigation[pathFor: .library].last else {
      Issue.record("No seeded series route")
      return
    }
    #expect(
      series
        == .init(entity: .init(kind: .series, entityID: "s", name: "Inspector Montalbano", libraryID: "lib")))
  }

  @Test func bookAndShowRoutesCarryTheirSummary() {
    let navigation = NavigationModel(presentation: .shell)
    let summary = Self.summary("i")
    LibraryOpenRequest.book("i", seed: summary).apply(to: navigation, showsPodcastsTab: true) { _ in }
    guard case .itemDetail("i", let book) = navigation[pathFor: .library].last else {
      Issue.record("No book route")
      return
    }
    #expect(book == summary)
    LibraryOpenRequest.show("i", seed: summary).apply(to: navigation, showsPodcastsTab: true) { _ in }
    guard case .podcastShow("i", _, let show) = navigation[pathFor: .podcasts].last else {
      Issue.record("No show route")
      return
    }
    #expect(show == summary)
  }

  @Test func summariesComeFromTheScreensOwnSource() async {
    let native = FakeNativePodcastShowsReading()
    native.pushShow(Self.summary("rss:7"), itemID: "rss:7")
    let library = FakeLibraryReading()
    let seeds = LibraryOpenSeeds(library: library, nativeShows: native)
    #expect(await seeds.fill(.show("rss:7"), within: .seconds(30)) == .show("rss:7", seed: Self.summary("rss:7")))
    #expect(library.itemDetailObservationCount == 0)

    async let book = seeds.fill(.book("b"), within: .seconds(30))
    #expect(await waitUntil { library.itemDetailSubscriberCount == 1 })
    library.pushItemDetail(Self.summary("b"))
    #expect(await book == .book("b", seed: Self.summary("b")))
    #expect(native.observedItemIDs == ["rss:7"])
  }

  /// Neither fake answers here, as when the store keeps failing.
  @Test func anOpenGoesAheadWithoutASummary() async {
    let seeds = LibraryOpenSeeds(library: FakeLibraryReading(), nativeShows: FakeNativePodcastShowsReading())
    #expect(await seeds.fill(.book("b"), within: .zero) == .book("b"))
    #expect(await seeds.fill(.show("rss:7"), within: .zero) == .show("rss:7"))
    #expect(await seeds.fill(.episode("s", "e"), within: .zero) == .episode("s", "e"))
  }

  @Test func onlyPushedPagesSkipTheirAnimation() {
    let navigation = NavigationModel(presentation: .shell)
    let pushed: [LibraryOpenRequest] = [
      .book("b"), .show("s"), .author("a", "lib", title: "A"), .series("s", "lib", title: "S"),
    ]
    for request in pushed { #expect(request.skipsAnimation(in: navigation)) }
    #expect(!LibraryOpenRequest.episode("s", "e").skipsAnimation(in: navigation))
    #expect(!LibraryOpenRequest.search("Dune").skipsAnimation(in: navigation))
    navigation.setItemDetailPresentation(.card)
    #expect(!LibraryOpenRequest.book("b").skipsAnimation(in: navigation))
    #expect(LibraryOpenRequest.show("s").skipsAnimation(in: navigation))
  }

  private static func summary(_ id: String) -> ItemSummary {
    ItemSummary(
      serverItemId: id, mediaKind: "book", title: "Title", author: "Author", durationSeconds: nil,
      category: .audiobook)
  }
}
