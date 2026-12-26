import ABSApi
import AppModel
import Foundation
import Observation
import Persistence
import TestSupport
import Testing

@testable import Whirr

@Suite("Library shell presentation", .timeLimit(.minutes(1)))
struct LibraryShellPresentationTests {
  @MainActor @Test func shortcutsFitTheLongestLabelInEveryColumn() {
    let fits = PodcastsLibraryShortcutPresentation.fitsAcross
    #expect(fits(900, 3, 240))
    #expect(!fits(690, 3, 240))
    #expect(!fits(900, 3, 320))
  }

  @Test("reselecting the Library tab requests a scroll to its top edge")
  func libraryTabReselectionRequestsScrollToTop() {
    var requests = LibraryReselectRequests()

    requests.record(.library, current: .library)
    requests.record(.library, current: .library)

    #expect(requests.count == 2)
  }

  @Test("only a Library reselect is worth writing shell state for")
  func onlyLibraryReselectIsWorthWritingState() {
    #expect(LibraryReselectRequests.isReselect(.library, current: .library))
    #expect(LibraryReselectRequests.isReselect(.library, current: .home) == false)
    #expect(LibraryReselectRequests.isReselect(.home, current: .home) == false)
    #expect(LibraryReselectRequests.isReselect(.search, current: .library) == false)
  }

  @Test("arriving at Library from another tab requests no scroll")
  func arrivingAtLibraryRequestsNoScroll() {
    var requests = LibraryReselectRequests()

    requests.record(.library, current: .home)

    #expect(requests == LibraryReselectRequests())
  }

  @Test("reselecting another tab requests no Library scroll")
  func reselectingAnotherTabRequestsNoLibraryScroll() {
    var requests = LibraryReselectRequests()

    requests.record(.home, current: .home)
    requests.record(.podcasts, current: .podcasts)
    requests.record(.search, current: .search)

    #expect(requests == LibraryReselectRequests())
  }

  @Test("settings and episode sheets suspend editorial palette work")
  func settingsAndEpisodeSheetsSuspendEditorialPaletteWork() {
    #expect(
      EditorialSuspensionPolicy.suspended(
        settingsPresented: true, episodePresented: false, itemDetailPresented: false,
        playerPresented: false))
    #expect(
      EditorialSuspensionPolicy.suspended(
        settingsPresented: false, episodePresented: true, itemDetailPresented: false,
        playerPresented: false))
    #expect(
      EditorialSuspensionPolicy.suspended(
        settingsPresented: false, episodePresented: false, itemDetailPresented: false,
        playerPresented: true))
  }

  @Test("editorial suspension is false only when all presentations are inactive")
  func editorialSuspensionPolicyIsFalseOnlyWhenAllPresentationsAreInactive() {
    #expect(
      EditorialSuspensionPolicy.suspended(
        settingsPresented: true, episodePresented: false, itemDetailPresented: false,
        playerPresented: false))
    #expect(
      EditorialSuspensionPolicy.suspended(
        settingsPresented: false, episodePresented: true, itemDetailPresented: false,
        playerPresented: false))
    #expect(
      EditorialSuspensionPolicy.suspended(
        settingsPresented: false, episodePresented: false, itemDetailPresented: false,
        playerPresented: true))
    #expect(
      EditorialSuspensionPolicy.suspended(
        settingsPresented: false, episodePresented: false, itemDetailPresented: false,
        playerPresented: false) == false)
  }

  @Test("the regular-width item detail card suspends editorial palette work")
  func itemDetailCardSuspendsEditorialPaletteWork() {
    #expect(
      EditorialSuspensionPolicy.suspended(
        settingsPresented: false, episodePresented: false, itemDetailPresented: true,
        playerPresented: false))
  }

  @Test("overlapping presentations keep suspension until the last completion")
  func overlappingPresentationsKeepSuspensionUntilTheLastCompletion() {
    var settingsPresented = true
    var episodePresented = true
    var playerPresented = true

    #expect(
      EditorialSuspensionPolicy.suspended(
        settingsPresented: settingsPresented,
        episodePresented: episodePresented,
        itemDetailPresented: false,
        playerPresented: playerPresented))

    // Settings has completed dismissal, but the episode presentation is still active.
    settingsPresented = false
    #expect(
      EditorialSuspensionPolicy.suspended(
        settingsPresented: settingsPresented,
        episodePresented: episodePresented,
        itemDetailPresented: false,
        playerPresented: playerPresented))

    // The episode has completed dismissal, but the player is still active.
    episodePresented = false
    #expect(
      EditorialSuspensionPolicy.suspended(
        settingsPresented: settingsPresented,
        episodePresented: episodePresented,
        itemDetailPresented: false,
        playerPresented: playerPresented))

    // The last active presentation has completed dismissal.
    playerPresented = false
    #expect(
      EditorialSuspensionPolicy.suspended(
        settingsPresented: settingsPresented,
        episodePresented: episodePresented,
        itemDetailPresented: false,
        playerPresented: playerPresented) == false)
  }

  @Test("podcast item selection defers navigation until after the current transaction")
  func podcastSelectionDefersNavigationUntilAfterCurrentTransaction() {
    #expect(
      LibraryShellPresentation.selectionNavigationScheduling(for: .podcast)
        == .afterCurrentTransaction)
  }

  @Test("book item selection remains deferred behind palette preparation")
  func bookSelectionRemainsDeferredBehindPalettePreparation() {
    #expect(
      LibraryShellPresentation.selectionNavigationScheduling(for: .audiobook)
        == .afterPalettePreparation)
    #expect(
      LibraryShellPresentation.selectionNavigationScheduling(for: .ebook)
        == .afterPalettePreparation)
  }

  @Test("item-detail selection preflights the destination's exact artwork identity")
  func detailArtworkPreflightIdentity() {
    let scope = ArtworkAccountScope("account-1")

    let twoX = LibraryShellPresentation.detailArtworkPreflightKey(
      for: .itemDetail(itemID: "book-1"), source: .audiobookshelf(scope), displayScale: 2)
    let threeX = LibraryShellPresentation.detailArtworkPreflightKey(
      for: .itemDetail(itemID: "book-1"), source: .audiobookshelf(scope), displayScale: 3)

    #expect(
      twoX
        == ArtworkKey(
          accountScope: scope,
          itemID: "book-1",
          variant: .highFidelity(pixelWidth: 768),
          revision: .unversioned))
    #expect(
      threeX
        == ArtworkKey(
          accountScope: scope,
          itemID: "book-1",
          variant: .highFidelity(pixelWidth: 1024),
          revision: .unversioned))
  }

  @Test("podcast-show preflight uses its seeded provider artwork identity")
  func podcastShowPreflightUsesSeededArtworkIdentity() throws {
    let defaultSource = ArtworkSource.audiobookshelf(ArtworkAccountScope("account-1"))
    let rssArtwork = try #require(
      RSSArtworkSource(
        feedIdentity: "rss:7", artworkURL: URL(string: "https://example.com/show.jpg")!,
        feedURL: URL(string: "https://example.com/feed.xml")!))
    let rssSource = ArtworkSource.rss(rssArtwork)
    let rssSeed = ItemSummary(
      serverItemId: "rss:7", mediaKind: "podcast", title: "RSS", author: nil,
      durationSeconds: nil, category: .podcast,
      artworkURL: URL(string: "https://example.com/show.jpg"),
      artworkFeedURL: URL(string: "https://example.com/feed.xml"))
    let serverSeed = ItemSummary(
      serverItemId: "server-show", mediaKind: "podcast", title: "Server", author: nil,
      durationSeconds: nil, category: .podcast)

    #expect(
      LibraryShellPresentation.detailArtworkPreflightKey(
        for: .podcastShow(itemID: "rss:7", seed: rssSeed), source: rssSource, displayScale: 3)
        == ArtworkKey(
          source: rssSource, itemID: "rss:7",
          variant: .homeCard(displaySize: Double(HomeView.cardCoverSize), displayScale: 3),
          revision: .unversioned))
    #expect(
      LibraryShellPresentation.detailArtworkPreflightKey(
        for: .podcastShow(itemID: "server-show", seed: serverSeed), source: defaultSource,
        displayScale: 3)
        == ArtworkKey(
          source: defaultSource, itemID: "server-show",
          variant: .homeCard(displaySize: Double(HomeView.cardCoverSize), displayScale: 3),
          revision: .unversioned))
    #expect(
      LibraryShellPresentation.detailArtworkPreflightKey(
        for: .podcastShow(itemID: "rss:7"), source: rssSource, displayScale: 3) == nil)
    #expect(
      LibraryShellPresentation.detailArtworkPreflightKey(
        for: .itemDetail(itemID: ""), source: defaultSource, displayScale: 3) == nil)
  }

  @MainActor
  @Test("navigation can change without awaiting artwork preflight")
  func artworkPreflightDoesNotBlockNavigation() async {
    let key = ArtworkKey(
      accountScope: ArtworkAccountScope("account-1"),
      itemID: "book-1",
      variant: .highFidelity(pixelWidth: 1024),
      revision: .unversioned)
    let operation = BlockingSelectionArtworkOperation()
    let preflight = LibrarySelectionArtworkPreflight()
    let navigation = NavigationModel()
    navigation.enterShell()

    preflight.start(key: key) { key in await operation.load(key) }
    navigation.navigate(to: .itemDetail(itemID: "book-1"))

    #expect(navigation[pathFor: .home] == [.itemDetail(itemID: "book-1")])
    await operation.waitUntilStarted(key)
    preflight.start(key: nil) { _ in }
  }

  @MainActor
  @Test("replacing a selection cancels only the obsolete preflight task")
  func replacingSelectionCancelsObsoletePreflight() async {
    let scope = ArtworkAccountScope("account-1")
    let first = ArtworkKey(
      accountScope: scope, itemID: "book-1", variant: .highFidelity(pixelWidth: 1024),
      revision: .unversioned)
    let second = ArtworkKey(
      accountScope: scope, itemID: "book-2", variant: .highFidelity(pixelWidth: 1024),
      revision: .unversioned)
    let operation = BlockingSelectionArtworkOperation()
    let preflight = LibrarySelectionArtworkPreflight()

    preflight.start(key: first) { key in await operation.load(key) }
    await operation.waitUntilStarted(first)
    preflight.start(key: second) { key in await operation.load(key) }

    await operation.waitUntilCancelled(first)
    await operation.waitUntilStarted(second)
    #expect(await operation.cancelledKeys == [first])
    preflight.start(key: nil) { _ in }
  }

  /// Without this, the transfer and the decode run to completion for a screen nobody is looking at.
  /// `start` is the only cancellation path, so a preflight outlives its destination until the next
  /// selection replaces it. `ArtworkImagePipeline` checks for cancellation before decoding, the
  /// expensive half. A preflight that never lets go stops that checkpoint from ever firing.
  @MainActor
  @Test("a dismissed destination releases the preflight it was opened for")
  func dismissedDestinationReleasesPreflight() async {
    let key = ArtworkKey(
      accountScope: ArtworkAccountScope("account-1"), itemID: "book-1",
      variant: .highFidelity(pixelWidth: 1024), revision: .unversioned)
    let operation = BlockingSelectionArtworkOperation()
    let preflight = LibrarySelectionArtworkPreflight()

    preflight.start(key: key) { key in await operation.load(key) }
    await operation.waitUntilStarted(key)
    preflight.destinationDisappeared(itemID: "book-1")

    await operation.waitUntilCancelled(key)
    #expect(await operation.cancelledKeys == [key])
  }

  /// A push from inside a detail screen covers the view below it, and SwiftUI disappears that view.
  /// This must not read as the newly selected item's destination going away.
  @MainActor
  @Test("a covered destination leaves the newer selection's preflight running")
  func coveredDestinationLeavesNewerPreflightRunning() async {
    let scope = ArtworkAccountScope("account-1")
    let first = ArtworkKey(
      accountScope: scope, itemID: "book-1", variant: .highFidelity(pixelWidth: 1024),
      revision: .unversioned)
    let second = ArtworkKey(
      accountScope: scope, itemID: "book-2", variant: .highFidelity(pixelWidth: 1024),
      revision: .unversioned)
    let operation = BlockingSelectionArtworkOperation()
    let preflight = LibrarySelectionArtworkPreflight()

    preflight.start(key: first) { key in await operation.load(key) }
    await operation.waitUntilStarted(first)
    preflight.start(key: second) { key in await operation.load(key) }
    await operation.waitUntilCancelled(first)
    await operation.waitUntilStarted(second)
    preflight.destinationDisappeared(itemID: "book-1")

    #expect(await operation.cancelledKeys == [first])
    preflight.start(key: nil) { _ in }
  }

  @Test("the settings shortcut appears on content roots but not settings itself")
  func settingsShortcutVisibility() {
    for section in NavigationModel.Section.allCases {
      #expect(
        LibraryShellPresentation.showsSettingsShortcut(in: section) == (section != .settings),
        "\(section)")
    }
  }

  @Test("shelf roots keep a large title that never collapses; the others keep the default")
  func shelfRootsUseInlineLargeTitles() {
    for section in [
      NavigationModel.Section.home, .library, .podcasts, .shows, .downloads, .upNext,
    ] {
      #expect(LibraryShellPresentation.usesInlineLargeTitle(in: section), "\(section)")
    }
    #expect(LibraryShellPresentation.usesInlineLargeTitle(in: .search) == false)
    #expect(LibraryShellPresentation.usesInlineLargeTitle(in: .settings) == false)
  }

  @Test("only Search drops its root title from the bar")
  func onlySearchHidesRootTitle() {
    for section in NavigationModel.Section.allCases {
      #expect(
        LibraryShellPresentation.hidesRootTitle(in: section) == (section == .search),
        "\(section)")
    }
  }

  @Test("Settings carries no shell status glyphs, so its close button keeps the leading edge")
  func settingsHasNoShellStatus() {
    for section in NavigationModel.Section.allCases {
      #expect(
        LibraryShellPresentation.showsShellStatus(in: section) == (section != .settings),
        "\(section)")
    }
  }

  // MARK: - The podcasts-only shell

  private static let tabSets: [NavigationModel.TabSet] = [.connected, .podcastsOnly]

  @Test("the mode draws Home, Library, Up Next and Search, and its tab table agrees")
  func podcastsOnlyTabTable() {
    let tabs = PodcastsOnlyShellPresentation.tabs

    // Search is drawn beside the table with the search role, not from it.
    #expect(tabs.map(\.section) + [.search] == NavigationModel.TabSet.podcastsOnly.sections)
    #expect(tabs.map(\.title) == ["Home", "Library", "Up Next"])
    #expect(
      tabs.map(\.systemImage) == [
        "house", "books.vertical", ListeningQueueSheetPresentation.upNextSymbol,
      ])
    #expect(tabs.compactMap(\.navigationTitle) == ["Home", "Library", "Up Next"])
    #expect(PodcastsOnlyShellPresentation.searchTitle == "Search")
    #expect(PodcastsOnlyShellPresentation.searchSystemImage == "magnifyingglass")
    #expect(
      NavigationModel.TabSet.connected.sections == [
        .home, .library, .podcasts, .search, .settings,
      ])
  }

  @Test("the mode's Library tab gives one Arrange control to the shell, between Add Podcast and the gear")
  func podcastsOnlyLibraryToolbarOrder() {
    #expect(
      LibraryShellPresentation.rootToolbarTrailingOrder(
        in: .shows, tabSet: .podcastsOnly, nativeSubscriptionsEnabled: true, isSelecting: false)
        == [.addFeed, .arrange, .settings])
  }

  @Test("the mode's Up Next tab leaves only the gear to the shell; its ⋯ is the screen's own")
  func podcastsOnlyUpNextToolbarOrder() {
    #expect(
      LibraryShellPresentation.rootToolbarTrailingOrder(
        in: .upNext, tabSet: .podcastsOnly, nativeSubscriptionsEnabled: true, isSelecting: false)
        == [.settings])
  }

  @Test("Search has the funnel in the connected set and only the gear in the mode")
  func searchToolbarOrderFollowsTheTabSet() {
    #expect(
      LibraryShellPresentation.rootToolbarTrailingOrder(
        in: .search, tabSet: .connected, nativeSubscriptionsEnabled: true, isSelecting: false)
        == [.filter, .settings])
    #expect(
      LibraryShellPresentation.rootToolbarTrailingOrder(
        in: .search, tabSet: .podcastsOnly, nativeSubscriptionsEnabled: true, isSelecting: false)
        == [.settings])
  }

  @Test("no set draws Downloads, so neither asks the shell for its toolbar")
  func downloadsHasNoToolbar() {
    for tabSet in Self.tabSets {
      #expect(
        LibraryShellPresentation.rootToolbarTrailingOrder(
          in: .downloads, tabSet: tabSet, nativeSubscriptionsEnabled: true, isSelecting: false
        ).isEmpty, "\(tabSet)")
    }
  }

  @Test("the connected set never draws the mode's Library tab, so it contributes no toolbar")
  func connectedSetHasNoToolbarForTheModeTab() {
    #expect(
      LibraryShellPresentation.rootToolbarTrailingOrder(
        in: .shows, tabSet: .connected, nativeSubscriptionsEnabled: true, isSelecting: false
      ).isEmpty)
  }

  @Test("the creator and narrator search actions are offered wherever a Search tab exists")
  func searchActionsFollowTheTabSet() {
    #expect(GlobalSearchActionsPresentation.isAvailable(tabSet: .connected))
    #expect(GlobalSearchActionsPresentation.isAvailable(tabSet: .podcastsOnly))
  }

  @Test("the Podcasts root's Saved for Later heading opens podcasts only when connected")
  func rootSavedForLaterRoute() {
    #expect(
      PodcastsViewPresentation.savedForLaterRoute(isPodcastsOnly: false)
        == .homeMore(section: .savedForLater, filter: .podcasts))
    #expect(
      PodcastsViewPresentation.savedForLaterRoute(isPodcastsOnly: true)
        == .homeMore(section: .savedForLater, filter: .all))
  }

  @Test("the Library tab opens Downloads, Saved for Later and Recently Finished from rows above the shows")
  func libraryShortcutRows() {
    let rows = PodcastsLibraryShortcutPresentation.rows

    #expect(rows.map(\.title) == ["Downloads", "Saved for Later", "Recently Finished"])
    #expect(
      rows.map(\.route) == [
        .homeMore(section: .downloaded, filter: .all),
        .homeMore(section: .savedForLater, filter: .all),
        .podcastRecentlyFinished,
      ])
  }

  @Test("the Library's Your Shows heading counts the whole collection and hides at zero")
  func libraryShowsHeadingCount() {
    #expect(PodcastsLibraryShortcutPresentation.showsHeadingTitle == "Your Shows")
    #expect(PodcastsLibraryShortcutPresentation.showsCountLabel(0) == nil)
    #expect(PodcastsLibraryShortcutPresentation.showsCountLabel(1) == "1 show")
    #expect(PodcastsLibraryShortcutPresentation.showsCountLabel(200) == "200 shows")
  }

  @Test("with no follows the shortcut rows stay reachable above a pass-through empty state")
  func libraryShortcutsReachableWithNoFollows() throws {
    #expect(PodcastsLibraryShortcutPresentation.rows.isEmpty == false)
    let empty = try #require(NativePodcastShowsViewPresentation.placeholder(for: .empty))
    // The header is drawn whatever the follow count; the empty state must not take its taps.
    #expect(empty.allowsHitTesting == false)
    #expect(NativePodcastShowsViewPresentation.placeholder(for: .loading)?.allowsHitTesting == false)
  }

  // MARK: - Toolbar orders

  @Test("the Library toolbar keeps Settings on the outside trailing edge")
  func libraryToolbarOrder() {
    #expect(
      LibraryShellPresentation.rootToolbarTrailingOrder(
        in: .library, tabSet: .connected, nativeSubscriptionsEnabled: true, isSelecting: false)
        == [.select, .filter, .settings])
    #expect(
      LibraryShellPresentation.rootToolbarTrailingOrder(
        in: .home, tabSet: .connected, nativeSubscriptionsEnabled: true, isSelecting: false)
        == [.settings])
    #expect(
      LibraryShellPresentation.rootToolbarTrailingOrder(
        in: .podcasts, tabSet: .connected, nativeSubscriptionsEnabled: true, isSelecting: false)
        == [.addFeed, .layout, .settings])
    #expect(
      LibraryShellPresentation.rootToolbarTrailingOrder(
        in: .podcasts, tabSet: .connected, nativeSubscriptionsEnabled: false, isSelecting: false)
        == [.layout, .settings])
    // The mode's Home is the same section; its layout lives on its Library tab.
    #expect(
      LibraryShellPresentation.rootToolbarTrailingOrder(
        in: .podcasts, tabSet: .podcastsOnly, nativeSubscriptionsEnabled: true, isSelecting: false)
        == [.addFeed, .settings])
  }

  @Test("Authors and Series keep the independent library funnel available")
  func entityBrowseToolbarOrder() {
    #expect(
      LibraryShellPresentation.rootToolbarTrailingOrder(
        in: .library, tabSet: .connected, nativeSubscriptionsEnabled: true, isSelecting: false)
        == [.select, .filter, .settings])
  }

  @Test("the Library toolbar places Select before the filter")
  func librarySelectPrecedesFilter() {
    let order = LibraryShellPresentation.rootToolbarTrailingOrder(
      in: .library, tabSet: .connected, nativeSubscriptionsEnabled: true, isSelecting: false)
    #expect(order.contains(.select))
    guard let selectIndex = order.firstIndex(of: .select),
      let filterIndex = order.firstIndex(of: .filter)
    else {
      Issue.record("The Library toolbar order must contain Select and filter: \(order)")
      return
    }
    #expect(selectIndex < filterIndex)
  }

  @Test("Settings is last in every non-empty toolbar order")
  func settingsIsLastInEveryNonEmptyToolbarOrder() {
    for section in NavigationModel.Section.allCases {
      for tabSet in Self.tabSets {
        for nativeSubscriptionsEnabled in [true, false] {
          let order = LibraryShellPresentation.rootToolbarTrailingOrder(
            in: section, tabSet: tabSet,
            nativeSubscriptionsEnabled: nativeSubscriptionsEnabled,
            isSelecting: false)
          guard order.isEmpty == false else { continue }
          #expect(
            order.last == .some(.settings),
            "\(tabSet) \(section) puts a control outside Settings: \(order)")
        }
      }
    }
  }

  @Test("selection suppresses every section's root toolbar order")
  func selectingSuppressesEveryRootToolbarOrder() {
    for section in NavigationModel.Section.allCases {
      for tabSet in Self.tabSets {
        for nativeSubscriptionsEnabled in [true, false] {
          #expect(
            LibraryShellPresentation.rootToolbarTrailingOrder(
              in: section, tabSet: tabSet,
              nativeSubscriptionsEnabled: nativeSubscriptionsEnabled,
              isSelecting: true
            ).isEmpty,
            "\(tabSet) \(section) exposes shell toolbar controls while selecting")
        }
      }
    }
  }

  /// The funnel comes from this list, like everything else in the trailing group. A funnel declared
  /// in `SearchView` at `.primaryAction` sits at a different level from the shell's gear, so
  /// neither decides their order, and the buttons come out mirrored against the Library's.
  @Test("Search carries a filter, in the same order relative to Settings as the Library's")
  func searchToolbarOrder() {
    #expect(
      LibraryShellPresentation.rootToolbarTrailingOrder(
        in: .search, tabSet: .connected, nativeSubscriptionsEnabled: true, isSelecting: false)
        == [.filter, .settings])
  }

  /// Wherever both appear, the funnel sits inboard of the gear. This is asserted across every
  /// section and both sets, not just the two known ones, so a later section cannot introduce a
  /// third order.
  @Test("the filter is always inboard of Settings, in every section that has both")
  func filterAlwaysPrecedesSettings() {
    for section in NavigationModel.Section.allCases {
      for tabSet in Self.tabSets {
        let order = LibraryShellPresentation.rootToolbarTrailingOrder(
          in: section, tabSet: tabSet, nativeSubscriptionsEnabled: true, isSelecting: false)
        guard let filterIndex = order.firstIndex(of: .filter),
          let settingsIndex = order.firstIndex(of: .settings)
        else { continue }
        #expect(
          filterIndex < settingsIndex, "\(tabSet) \(section) puts Settings inboard of the filter")
      }
    }
  }

  /// Add Podcast sits inboard of the gear, wherever a section has both. It is pinned across every
  /// section and both sets, as the funnel is.
  @Test("Add Podcast is always inboard of Settings, in every section that has both")
  func addFeedAlwaysPrecedesSettings() {
    for section in NavigationModel.Section.allCases {
      for tabSet in Self.tabSets {
        for nativeSubscriptionsEnabled in [true, false] {
          let order = LibraryShellPresentation.rootToolbarTrailingOrder(
            in: section, tabSet: tabSet,
            nativeSubscriptionsEnabled: nativeSubscriptionsEnabled,
            isSelecting: false)
          guard let addIndex = order.firstIndex(of: .addFeed),
            let settingsIndex = order.firstIndex(of: .settings)
          else { continue }
          #expect(
            addIndex < settingsIndex,
            "\(tabSet) \(section) puts Settings inboard of Add Podcast")
        }
      }
    }
  }

  /// Shows' Arrange menu sits between Add Podcast and the gear.
  @Test("Shows' Arrange menu is outboard of Add Podcast, in every order that has it")
  func showsControlsPrecedeAddFeedAndSettings() {
    for section in NavigationModel.Section.allCases {
      for tabSet in Self.tabSets {
        let order = LibraryShellPresentation.rootToolbarTrailingOrder(
          in: section, tabSet: tabSet, nativeSubscriptionsEnabled: true, isSelecting: false)
        guard let arrangeIndex = order.firstIndex(of: .arrange) else { continue }
        if let addIndex = order.firstIndex(of: .addFeed) {
          #expect(arrangeIndex > addIndex, "\(tabSet) \(section) puts Arrange outboard of Add Podcast")
        }
      }
    }
  }

  /// `LibraryShellView.rootToolbar` declares its items in `allCases` order and takes only
  /// membership from the order above, because `ForEach` is not usable inside
  /// `ToolbarContentBuilder`. That holds only while every section's order is a subsequence of
  /// `allCases`. Otherwise the shell would silently render an arrangement other than the one
  /// requested. This test checks that assumption in both sets.
  @Test("every section's toolbar order is one the shell can actually render, in that order")
  func toolbarOrdersAreExpressibleByTheShell() {
    let canonical = LibraryShellPresentation.RootToolbarTrailingItem.allCases
    for section in NavigationModel.Section.allCases {
      for tabSet in Self.tabSets {
        for nativeSubscriptionsEnabled in [true, false] {
          let order = LibraryShellPresentation.rootToolbarTrailingOrder(
            in: section, tabSet: tabSet,
            nativeSubscriptionsEnabled: nativeSubscriptionsEnabled,
            isSelecting: false)
          var remaining = canonical[...]
          for item in order {
            guard let index = remaining.firstIndex(of: item) else {
              Issue.record(
                "\(tabSet) \(section) asks for \(order), which is not a subsequence of \(canonical)")
              break
            }
            remaining = remaining[remaining.index(after: index)...]
          }
        }
      }
    }
  }

  @Test("each root navigation stack keeps its tab identity")
  func rootNavigationStackIdentity() {
    for section in NavigationModel.Section.allCases {
      #expect(LibraryShellPresentation.navigationStackIdentity(for: section) == section)
    }
  }

  @MainActor
  @Test("the settings sheet binding reads and writes NavigationModel's presentation")
  func settingsPresentationBindingRoundTrips() {
    let navigation = NavigationModel()
    navigation.enterShell()
    let binding = SettingsPresentationBinding(navigation: navigation)

    #expect(binding.get == false)

    binding.set(true)
    #expect(navigation.settingsPresentation == .presented)
    #expect(binding.get)

    binding.set(false)
    #expect(navigation.settingsPresentation == .dismissed)
    #expect(binding.get == false)
  }

  /// Raising and dropping settings must leave the current section untouched, so dismissal returns
  /// you to where you were, not to an arbitrary tab.
  @MainActor
  @Test("presenting settings over a section leaves that section selected")
  func settingsSheetNeverChangesTheSelectedSection() {
    let navigation = NavigationModel()
    navigation.enterShell()
    navigation.section = .library
    let binding = SettingsPresentationBinding(navigation: navigation)

    binding.set(true)
    #expect(navigation.section == .library)

    binding.set(false)
    #expect(navigation.section == .library)
  }

  @MainActor
  @Test("navigate-driven settings entry arms selection suspension from the present edge")
  func navigateDrivenSettingsEntryBeginsSelectionSuspension() {
    let navigation = NavigationModel()
    navigation.enterShell()
    navigation.navigate(
      to: NavigationModel.Destination(section: .settings, path: [.podcastSettings]))
    #expect(navigation.settingsPresentation == .presented)
  }

  @Test("only Titles carries the Select control, and the shell decides that from the mode")
  func selectionEntryPresenceFollowsBrowseMode() {
    for mode in LibraryBrowsePresentation.Mode.allCases {
      #expect(
        LibraryShellPresentation.showsSelectionEntry(in: mode) == (mode == .titles),
        "\(mode) disagrees with Titles-only selection")
    }
  }
}

private actor BlockingSelectionArtworkOperation {
  private(set) var startedKeys: Set<ArtworkKey> = []
  private(set) var cancelledKeys: [ArtworkKey] = []

  func load(_ key: ArtworkKey) async {
    startedKeys.insert(key)
    await withTaskCancellationHandler {
      // Models an operation that blocks until cancelled. `Task.sleep` throws only on cancellation,
      // and unwinding is the behaviour under test, so the error is handled rather than swallowed
      // with `try?`.
      do {
        try await Task.sleep(for: .seconds(60))
      } catch {
        return
      }
    } onCancel: {
      Task { await self.recordCancellation(key) }
    }
  }

  /// Polls on the caller's isolation, not this actor's. The preflight starts on the main actor, so
  /// only polls that also queue there use up the budget while the main actor is busy.
  func waitUntilStarted(
    _ key: ArtworkKey,
    isolation: isolated (any Actor)? = #isolation,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async {
    await waitUntil(isolation: isolation, sourceLocation: sourceLocation) {
      await self.startedKeys.contains(key)
    }
  }

  func waitUntilCancelled(
    _ key: ArtworkKey,
    isolation: isolated (any Actor)? = #isolation,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async {
    await waitUntil(isolation: isolation, sourceLocation: sourceLocation) {
      await self.cancelledKeys.contains(key)
    }
  }

  private func recordCancellation(_ key: ArtworkKey) {
    cancelledKeys.append(key)
  }
}

/// `TabView` compares its selection binding on every shell body evaluation. A closure `Binding` is
/// a new location each time, whereas a key path on this one relay is the same location each time.
@MainActor
@Suite struct LibraryTabSelectionRelayTests {
  @Test func readsTheCurrentSection() {
    let navigation = NavigationModel()
    let relay = LibraryTabSelectionRelay()
    relay.read = { navigation.section }

    navigation.section = .search

    #expect(relay.selection == .search)
  }

  @Test func writesGoThroughTheWriteClosureIncludingReselects() {
    let relay = LibraryTabSelectionRelay()
    var writes: [NavigationModel.Section] = []
    relay.read = { .library }
    relay.write = { writes.append($0) }

    relay.selection = .library
    relay.selection = .home

    #expect(writes == [.library, .home])
  }

  @Test func readingTheSelectionTracksTheNavigationSection() {
    let navigation = NavigationModel()
    let relay = LibraryTabSelectionRelay()
    relay.read = { navigation.section }
    let notified = Locked(false)
    withObservationTracking {
      _ = relay.selection
    } onChange: {
      notified.withValue { $0 = true }
    }

    navigation.section = .search

    #expect(notified.value)
  }
}
