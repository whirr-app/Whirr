import ABSApi
import AppModel
import DesignSystem
import Persistence
import PodcastFeeds
import SwiftUI
import SyncEngine

/// The podcasts-only shell's tab roots (Home, Library, Up Next, Search), and the root the connected Podcasts tab and the
/// mode's Home share. Everything here reads the shell's stored content value and dependencies; no
/// model is copied onto the shell.
extension LibraryShellView {
  /// The mode's tab content for one of `PodcastsOnlyShellPresentation.tabs`. A switch rather than
  /// a keyed lookup so a new tab cannot ship without a screen.
  @ViewBuilder
  func podcastsOnlyTabContent(for section: NavigationModel.Section) -> some View {
    switch section {
    case .podcasts: podcastsOnlyHomeContent
    case .shows: podcastsOnlyLibraryContent
    case .upNext: podcastsOnlyUpNextContent
    case .search: podcastsOnlySearchContent
    // Downloads is a row on the Library tab, not a tab: the mode redirects the section.
    case .home, .library, .downloads, .settings: EmptyView()
    }
  }

  /// One `PodcastsView` for both the connected Podcasts tab and the mode's Home, so their rows and
  /// callbacks cannot drift. Only the title, the duplicate filter chips and the Stats card differ.
  func podcastsRoot(
    title: String,
    hidesFilterPicker: Bool,
    listeningStats: PodcastsListeningStats?,
    bringYourShows: BringYourShowsContent? = nil,
    isPodcastsOnly: Bool = false,
    upNext: PodcastsUpNext? = nil,
    onOpenLibrary: @escaping () -> Void = {}
  ) -> some View {
    PodcastsView(
      listeningModel: podcastListeningModel,
      latestModel: podcastLatestModel,
      showsModel: podcastShowsOrderedModel,
      nativeShowsModel: nativePodcastShowsModel,
      hasIncludedPodcastLibrary: root.hasIncludedPodcastLibrary,
      nativeSubscriptionsEnabled: root.nativeSubscriptionsEnabled,
      rssDownloadsReading: dependencies.rssDownloadsReading,
      downloadIntents: dependencies.downloadIntents,
      coverClient: dependencies.coverClient,
      paletteService: dependencies.paletteService,
      downloadStatus: downloadStatus,
      playback: playback,
      actions: actions,
      notificationModel: podcastNotificationSettingsModel,
      onSelectShow: {
        navigation.navigate(to: PodcastNavigationPresentation.route(item: $0))
      },
      onSelectDownloadedShow: {
        navigation.navigate(
          to: PodcastNavigationPresentation.route(item: $0, podcastFilter: .downloaded))
      },
      onSelectEpisode: selectEpisode,
      finishedReader: homeModel.finishedReader,
      onOpenFinished: { navigation.navigate(to: .podcastRecentlyFinished) },
      episodeBadgeReader: dependencies.podcastShowActivityReading,
      episodeBadgePreference: episodeBadgePreference,
      layout: connectedShowsLayout,
      libraryActivityReader: dependencies.nativePodcastShowsReading,
      onOpenContinueListening: {
        navigation.navigate(to: .podcastContinueListening)
      },
      onOpenLatestEpisodes: {
        navigation.navigate(to: .latestEpisodes)
      },
      // One Your Shows heading picks the initial source from the current followed collection and
      // keeps both route tokens.
      onOpenShows: {
        navigation.navigate(
          to: PodcastShowsHostViewPresentation.headingRoute(
            nativeSubscriptionsEnabled: root.nativeSubscriptionsEnabled,
            hasFollowedShows: nativePodcastShowsModel.shows.isEmpty == false))
      },
      onAddFeed: presentAddFeedSheet,
      onOpenSmartList: { navigation.navigate(to: .smartList(id: $0)) },
      onOpenSmartLists: { navigation.navigate(to: .smartLists) },
      onSearch: showSearch,
      bringYourShows: bringYourShows,
      hidesFilterPicker: hidesFilterPicker,
      navigationTitle: title,
      listeningStats: listeningStats,
      isPodcastsOnly: isPodcastsOnly,
      feedRefreshFailed: root.podcastFeedRefreshFailed,
      refreshFeeds: {
        await root.refreshPodcastFeeds()
        return root.podcastFeedRefreshFailed
      },
      upNext: upNext,
      onOpenSavedForLater: {
        navigation.navigate(to: PodcastsViewPresentation.savedForLaterRoute(isPodcastsOnly: isPodcastsOnly))
      },
      onOpenLibrary: onOpenLibrary)
  }

  /// Up Next's rows open the show or episode behind them through the shell's own navigation: the
  /// queue here is raised from Home or is a tab, so nothing reveals from or collapses the player.
  var homeUpNext: PodcastsUpNext {
    PodcastsUpNext(
      model: homeListeningQueue.resolve(makeListeningQueueModel),
      onOpen: openQueuedRow,
      onOpenPlayer: { navigation.expandPlayer() },
      artworkSources: followedShowArtworkSources)
  }

  /// A show pushes onto the current tab's stack; an episode raises the shell's episode card.
  func openQueuedRow(_ identity: ListeningIdentity, _ category: ItemMediaCategory) {
    switch ListeningQueueSheetPresentation.openDestination(identity: identity, category: category) {
    case .episodeCard(let ref): selectEpisode(itemID: ref.itemID, episodeID: ref.episodeID)
    case .route(let route): navigation.navigate(to: route)
    }
  }

  /// The mode's Up Next tab: the queue on the shell's stack, on the shell's long-lived queue model
  /// so Clear/Undo outlives a tab switch. The mode's Home has no Up Next section. Nothing here
  /// dismisses.
  var podcastsOnlyUpNextContent: some View {
    section(.upNext) {
      ListeningQueueSheet(
        model: homeListeningQueue.resolve(makeListeningQueueModel),
        coverClient: dependencies.coverClient,
        playback: playback,
        onOpen: openQueuedRow,
        onDismiss: {},
        style: .tab,
        paletteService: dependencies.paletteService,
        followedShowArtworkSources: followedShowArtworkSources,
        onOpenNowPlaying: { navigation.expandPlayer() },
        onBrowseEpisodes: { navigation.navigate(to: .latestEpisodes) }
      )
      .navigationTitle(PodcastsOnlyShellPresentation.title(for: .upNext))
    }
  }

  /// The mode's Home: the Podcasts root without its All / Your Shows / Downloaded chips, plus the
  /// Listening Stats card at its foot. The onboarding sheet is built here, so
  /// the connected Podcasts tab never receives one.
  var podcastsOnlyHomeContent: some View {
    section(.podcasts) {
      podcastsRoot(
        title: PodcastsOnlyShellPresentation.title(for: .podcasts),
        hidesFilterPicker: true,
        listeningStats: PodcastsListeningStats(
          model: listeningStatsModel,
          catalogued: { dependencies.library.currentItemDetail(itemId: $0) },
          onOpen: {
            navigation.navigate(
              to: HomeViewPresentation.detailRoute(for: .listeningStats, selectedFilter: .all))
          }),
        bringYourShows: BringYourShowsContent(
          subscriptionOPMLModel: subscriptionOPMLModel,
          podcastRefreshing: dependencies.podcastRefreshing,
          listeningStatsModel: listeningStatsModel,
          onAddPodcast: presentAddFeedSheet),
        isPodcastsOnly: true,
        onOpenLibrary: { navigation.section = .shows })
    }
  }

  /// The mode's Library tab (the `.shows` section): the Downloads and Saved for Later rows above
  /// the followed-shows grid. The shell declares its Arrange menu (see `rootToolbar`), so the
  /// screen declares none, and both share `nativePodcastShowsEditingSession`.
  var podcastsOnlyLibraryContent: some View {
    let activity = PodcastLibraryActivity(
      counts: libraryActivity, needsAttention: { nativePodcastShowsModel.needsAttention(itemID: $0) })
    let needsCounts = showGridDensityStore.density == .list || showGridDensityStore.hideCaughtUp
    let visible = nativePodcastShowsModel.shows.filter {
      activity.isVisible(
        $0.serverItemId, hideCaughtUp: showGridDensityStore.hideCaughtUp,
        editing: nativePodcastShowsEditingSession.isEditing)
    }
    return section(.shows) {
      NativePodcastShowsView(
        model: nativePodcastShowsModel,
        coverClient: dependencies.coverClient,
        paletteService: dependencies.paletteService,
        playback: playback,
        actions: actions,
        onSelectShow: {
          navigation.navigate(to: PodcastNavigationPresentation.route(item: $0))
        },
        onSearch: showSearch,
        editingSession: $nativePodcastShowsEditingSession,
        layout: showGridDensityStore,
        libraryShows: visible,
        activity: activity,
        episodeBadges: libraryEpisodeBadgeCounts,
        header: {
          // One view: the grid pads and measures its header as a single band, and the
          // placeholder's inset depends on that height covering both rows.
          VStack(spacing: 0) {
            PodcastsLibraryShortcutRows(
              rows: PodcastsLibraryShortcutPresentation.rows,
              onOpen: { navigation.navigate(to: $0.route) })
            if let countLabel = PodcastsLibraryShortcutPresentation.showsCountLabel(
              visible.count)
            {
              PodcastsLibraryShowsHeading(countLabel: countLabel)
            } else if !nativePodcastShowsModel.shows.isEmpty {
              Text("All caught up")
                .font(.headline)
                .padding(.top, WhirrSpacing.medium)
              Button("Show All Shows") { showGridDensityStore.setHideCaughtUp(false) }
                .whirrMinimumHitTarget()
            }
          }
        }
      )
      .modifier(
        PodcastLibraryActivityObservation(
          counts: $libraryActivity, reader: dependencies.nativePodcastShowsReading,
          isActive: needsCounts)
      )
      .modifier(
        PodcastEpisodeBadgeObservation(
          counts: libraryEpisodeBadgeCounts, reader: dependencies.podcastShowActivityReading,
          preference: episodeBadgePreference,
          isVisible: showGridDensityStore.offersEpisodeBadges)
      )
      .navigationTitle(PodcastsOnlyShellPresentation.title(for: .shows))
    }
  }

  var podcastsOnlySearchContent: some View {
    section(.search) {
      if let searchModel = content.podcastSearchModel {
        PodcastSearchView(
          model: searchModel, discovery: searchDiscovery, paletteService: dependencies.paletteService,
          coverClient: dependencies.coverClient,
          onSelectGenre: { navigation.navigate(to: .podcastGenre($0)) },
          onSelectShow: { navigation.navigate(to: PodcastNavigationPresentation.route(item: $0)) },
          onSelectEpisode: selectEpisode,
          onPreviewLink: { link in
            pendingPodcastLink = link
            presentAddFeedSheet()
          },
          onOpenFollowedShow: { navigation.navigate(to: .podcastShow(itemID: $0)) })
      }
    }
    .onChange(of: navigation[pathFor: .search]) { _, path in
      // Pushing a show or switching tabs keeps the genre alive. Only retire it on removal.
      if let genre = searchDiscovery.directoryGenre, !path.contains(.podcastGenre(genre)) {
        searchDiscovery.clearQueryAfterAnyCommit()
      }
    }
  }

  /// Every Add Podcast entry: the toolbar's plus, Home's empty state, and the Podcasts root.
  func presentAddFeedSheet() {
    addFeedModel.reset()
    isAddFeedPresented = true
    updateEditorialWashSuspension()
  }
}
