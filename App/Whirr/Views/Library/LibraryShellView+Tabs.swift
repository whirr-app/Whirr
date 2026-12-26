import ABSApi
import AppModel
import DesignSystem
import Persistence
import PlayerCore
import ReaderCore
import SwiftUI
import SyncEngine

/// What the shell draws: the connected library shell, or the podcasts-only one. A Library or
/// Search tab needs its browse and search models, so the type system rules out mounting one
/// without them; the podcasts-only shell carries its own local `PodcastSearchModel` and no
/// library browse model. The connected shell carries the same local model as `directFeeds`, read
/// beside the library search for followed direct feeds.
enum LibraryShellContent {
  case library(browse: LibraryBrowseModel, search: SearchModel, directFeeds: PodcastSearchModel)
  case podcastsOnly(search: PodcastSearchModel)

  /// The models in a connected shell, and `nil` in the mode. The shell stores this value only, so
  /// a dependency slot can never drift from the composition that built it.
  var browseModel: LibraryBrowseModel? {
    switch self {
    case .library(let browse, _, _): browse
    case .podcastsOnly: nil
    }
  }

  var searchModel: SearchModel? {
    switch self {
    case .library(_, let search, _): search
    case .podcastsOnly: nil
    }
  }

  /// The mode's search model, and `nil` in the connected shell.
  var podcastSearchModel: PodcastSearchModel? {
    switch self {
    case .library: nil
    case .podcastsOnly(let search): search
    }
  }

  /// The connected Search's direct-feed model, and `nil` in the mode (its Search is that model).
  var directFeedSearchModel: PodcastSearchModel? {
    switch self {
    case .library(_, _, let directFeeds): directFeeds
    case .podcastsOnly: nil
    }
  }
}

extension LibraryShellView {
  /// One tab per drawn `NavigationModel.Section`, with the adaptive `.sidebarAdaptable`/
  /// `.tabBarMinimizeBehavior` styling. Split out from `body` so `.tabViewBottomAccessory` can
  /// attach to (or omit) the same view without rebuilding it inline in two `if`/`else` branches.
  /// Each tab's content is its own property, so no one expression carries every screen.
  var tabs: some View {
    TabView(selection: tabSelectionBinding) {
      switch content {
      case .library:
        Tab("Home", systemImage: "house", value: NavigationModel.Section.home) {
          homeTabContent
        }

        Tab("Library", systemImage: "books.vertical", value: NavigationModel.Section.library) {
          libraryTabContent
        }

        if showsPodcastsTab {
          Tab("Podcasts", systemImage: "antenna.radiowaves.left.and.right", value: NavigationModel.Section.podcasts) {
            podcastsTabContent
          }
        }

        Tab("Search", systemImage: "magnifyingglass", value: NavigationModel.Section.search, role: .search) {
          searchTabContent
        }
      case .podcastsOnly:
        // Home is the `.podcasts` section deliberately: RSS notification taps already name it,
        // and selecting it triggers the foreground refresh.
        ForEach(PodcastsOnlyShellPresentation.tabs, id: \.section) { tab in
          Tab(tab.title, systemImage: tab.systemImage, value: tab.section) {
            podcastsOnlyTabContent(for: tab.section)
          }
        }

        // Outside the `ForEach`: the table carries no tab role, and Search needs `.search` for
        // the tab bar's native field.
        Tab(
          PodcastsOnlyShellPresentation.searchTitle,
          systemImage: PodcastsOnlyShellPresentation.searchSystemImage,
          value: NavigationModel.Section.search, role: .search
        ) {
          podcastsOnlyTabContent(for: .search)
        }
      }
    }
    // Let the search tab own activation; manual focus requests race its native tab-bar morph.
    .tabViewSearchActivation(.searchTabSelection)
    .tabViewStyle(.sidebarAdaptable)
    .tint(AppChrome.tabTint(for: horizontalSizeClass, placement: tabPlacement, scheme: colorScheme))
    // A design choice, not a performance one. Minimising puts the accessory at `.inline`, where
    // `MiniPlayerView.showsSkipControls` is false, so a scroll would silently remove skip-back,
    // the control an audiobook listener reaches for most. Extra bottom viewport is not worth that.
    // Enabling it means changing what the accessory keeps when inline, not just this line.
    .tabBarMinimizeBehavior(.never)
  }

  private var homeTabContent: some View {
    section(.home) {
      HomeView(
        model: homeModel,
        latestEpisodesModel: podcastLatestModel,
        includeNativeFinishes: root.nativeSubscriptionsEnabled,
        listeningStatsModel: listeningStatsModel,
        coverClient: dependencies.coverClient,
        paletteService: dependencies.paletteService,
        playback: playback,
        actions: actions,
        upNext: homeUpNext,
        catalogued: { dependencies.library.currentItemDetail(itemId: $0) },
        onSelectItem: { item in
          select(
            item, artworkRole: .homeCard,
            displaySize: HomeView.cardCoverSize)
        },
        onPresentReader: presentReader,
        onResumeListening: resumeListening,
        onSelectDownloadedPodcast: { item in
          navigation.navigate(
            to: PodcastNavigationPresentation.route(item: item, podcastFilter: .downloaded))
        },
        onSelectEpisode: selectEpisode,
        onOpenSection: { navigation.navigate(to: $0) },
        onSearch: showSearch
      )
    }
  }

  @ViewBuilder private var libraryTabContent: some View {
    if let browseModel = content.browseModel {
      section(.library) {
        #if PERF_INVESTIGATION
          if MicrostutterAblation.deferInactiveLibrary, navigation.section != .library {
            Color.clear
          } else {
            libraryBrowseRoot(browseModel: browseModel)
          }
        #else
          libraryBrowseRoot(browseModel: browseModel)
        #endif
      }
    }
  }

  private var podcastsTabContent: some View {
    section(.podcasts) {
      podcastsRoot(
        title: "Podcasts", hidesFilterPicker: false, listeningStats: nil, upNext: homeUpNext)
    }
  }

  @ViewBuilder private var searchTabContent: some View {
    if let searchModel = content.searchModel {
      section(.search) {
        SearchView(
          model: searchModel,
          library: dependencies.library,
          coverClient: dependencies.coverClient, downloadStatus: downloadStatus,
          finishedStatus: finishedStatus,
          actions: actions, playback: playback,
          onSelect: { item in
            select(
              item, artworkRole: .libraryThumbnail,
              displaySize: WhirrMetric.thumbnailCoverSize)
          },
          onSelectWithSource: { item, source in
            select(
              item, artworkRole: .libraryThumbnail,
              displaySize: WhirrMetric.thumbnailCoverSize,
              transitionSource: source)
          },
          onSelectRoute: { navigation.navigate(to: $0) },
          onSelectEpisode: selectEpisode,
          onPresentReader: presentReader,
          onSearch: showSearch,
          directFeeds: root.nativeSubscriptionsEnabled ? content.directFeedSearchModel : nil,
          onSelectDirectFeedShow: {
            navigation.navigate(to: PodcastNavigationPresentation.route(item: $0))
          },
          // The composition's own discovery model: a composition serves one mode, so the
          // podcasts-only Search never shares it live.
          directory: root.nativeSubscriptionsEnabled ? searchDiscovery : nil,
          paletteService: dependencies.paletteService
        )
        .onChange(of: root.nativeSubscriptionsEnabled) {
          searchDiscovery.clearQueryAfterAnyCommit()
        }
      }
    }
  }

  /// Extracted so the diagnostic above can substitute a placeholder without duplicating this
  /// argument list in two branches. Ordinary builds render it unconditionally.
  @ViewBuilder private func libraryBrowseRoot(browseModel: LibraryBrowseModel) -> some View {
    #if PERF_INVESTIGATION
      if MicrostutterAblation.unboundedLibraryTab {
        unboundedLibraryBrowseRoot(browseModel: browseModel)
      } else {
        boundedLibraryBrowseRoot(browseModel: browseModel)
      }
    #else
      boundedLibraryBrowseRoot(browseModel: browseModel)
    #endif
  }

  /// `.equatable()` stops a `LibraryShellView` body evaluation (which `TabView` runs for every
  /// retained tab on every tab switch) from reaching the Library's catalogue rows. See
  /// `LibraryTabContent`.
  private func boundedLibraryBrowseRoot(browseModel: LibraryBrowseModel) -> some View {
    LibraryTabContent(
      mode: $libraryBrowseMode,
      selectionEntry: librarySelectionEntry,
      browseModel: browseModel,
      authorSeriesReading: dependencies.authorSeriesReading,
      libraryCollections: dependencies.libraryCollections,
      coverClient: dependencies.coverClient,
      downloadStatus: downloadStatus,
      finishedStatus: finishedStatus,
      actions: actions,
      playback: playback,
      relay: refreshedLibraryTabRelay(browseModel: browseModel),
      offlinePrompt: root.offlinePrompt,
      scrollToTopRequest: libraryReselectRequests.count
    )
    .equatable()
  }

  /// The relay's closures are rewritten on every body evaluation so they see the current copy of
  /// this view, while the relay reference (and so `LibraryTabContent`'s equality) is unchanged.
  /// The relay is a plain class, not observed state, so writing it here is not a state mutation
  /// during update.
  private func refreshedLibraryTabRelay(browseModel: LibraryBrowseModel) -> LibraryTabRelay {
    libraryTabRelay.onSelectTitle = { [self] item in
      select(
        item, artworkRole: .libraryThumbnail,
        displaySize: WhirrMetric.thumbnailCoverSize,
        podcastFilter: browseModel.filters.downloadedOnly ? .downloaded : nil)
    }
    libraryTabRelay.onSelectEntity = { [self] group in
      let seed = AuthorSeriesDestinationSeed(entity: group.entity, items: group.items)
      switch group.kind {
      case .author:
        navigation.navigate(
          to: .author(
            id: group.entityID, libraryID: group.libraryID, seed: seed))
      case .series:
        navigation.navigate(
          to: .series(
            id: group.entityID, libraryID: group.libraryID, seed: seed))
      case .book, .podcast, .episode:
        break
      }
    }
    libraryTabRelay.onPresentReader = { [self] itemID, title, category in
      presentReader(itemID: itemID, title: title, category: category)
    }
    libraryTabRelay.onSearch = { [self] query in showSearch(query) }
    libraryTabRelay.onSelectCollection = { [self] key in
      navigation.navigate(
        to: .libraryCollection(
          kind: key.kind, serverID: key.serverID, libraryID: key.serverLibraryID))
    }
    return libraryTabRelay
  }

  #if PERF_INVESTIGATION
    /// Closures handed straight to the root, so every shell body evaluation invalidates it. Lets
    /// an A/B/A run compare both shapes on one frozen binary.
    private func unboundedLibraryBrowseRoot(browseModel: LibraryBrowseModel) -> some View {
      LibraryBrowseRootView(
        mode: $libraryBrowseMode,
        selectionEntry: librarySelectionEntry,
        browseModel: browseModel,
        authorSeriesReading: dependencies.authorSeriesReading,
        libraryCollections: dependencies.libraryCollections,
        coverClient: dependencies.coverClient,
        downloadStatus: downloadStatus,
        finishedStatus: finishedStatus,
        actions: actions,
        playback: playback,
        onSelectTitle: { item in
          select(
            item, artworkRole: .libraryThumbnail,
            displaySize: WhirrMetric.thumbnailCoverSize,
            podcastFilter: browseModel.filters.downloadedOnly ? .downloaded : nil)
        },
        onSelectEntity: { group in
          let seed = AuthorSeriesDestinationSeed(entity: group.entity, items: group.items)
          switch group.kind {
          case .author:
            navigation.navigate(
              to: .author(
                id: group.entityID, libraryID: group.libraryID, seed: seed))
          case .series:
            navigation.navigate(
              to: .series(
                id: group.entityID, libraryID: group.libraryID, seed: seed))
          case .book, .podcast, .episode:
            break
          }
        },
        onPresentReader: presentReader,
        onSearch: showSearch,
        onSelectCollection: { key in
          navigation.navigate(
            to: .libraryCollection(
              kind: key.kind, serverID: key.serverID, libraryID: key.serverLibraryID))
        },
        scrollToTopRequest: libraryReselectRequests.count,
        offlinePrompt: root.offlinePrompt
      )
    }
  #endif

  /// Wraps the section binding rather than observing `navigation.section`, because a reselect is a
  /// write of the value the tab bar already holds, so `onChange` sees no change. The binding goes
  /// through `tabSelectionRelay` so it is the same location on every body evaluation.
  var tabSelectionBinding: Binding<NavigationModel.Section> {
    tabSelectionRelay.read = { [navigation] in navigation.section }
    tabSelectionRelay.write = { [self] selection in
      if LibraryReselectRequests.isReselect(selection, current: navigation.section) {
        libraryReselectRequests.record(selection, current: navigation.section)
      }
      if case .library = content, navigation.section == .search, selection != .search {
        // Leaving the connected Search withdraws its directory tick.
        searchDiscovery.clearQueryAfterAnyCommit()
      }
      navigation.section = selection
      if selection == .podcasts { root.podcastsTabSelected() }
    }
    return Bindable(tabSelectionRelay).selection
  }

}
