import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI
import SyncEngine

/// Podcasts use a different hierarchy from books: episodes are the active content and shows are
/// the collection. This root keeps that distinction visible instead of presenting shows as
/// "recently added" titles.
struct PodcastsView: View {
  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif
  @Bindable var listeningModel: HomeModel
  @Bindable var latestModel: HomeMoreModel
  /// The same `PodcastShowsModel` instance the pushed
  /// `.podcastShows` all-shows page renders (`RootComposition` composes it once), so the root's
  /// bounded preview and the full page can never disagree about order.
  @Bindable var showsModel: PodcastShowsModel
  @Bindable var nativeShowsModel: NativePodcastShowsModel
  let hasIncludedPodcastLibrary: Bool
  let nativeSubscriptionsEnabled: Bool
  let rssDownloadsReading: any RSSDownloadsReading
  let downloadIntents: any DownloadIntents
  let coverClient: any ArtworkServing
  let paletteService: CoverPaletteService
  let downloadStatus: DownloadStatusStore
  let playback: PlaybackModel
  let actions: ItemActionsModel
  /// The shell's one notification model, shared with Settings. Nil hosts never show the offer.
  let notificationModel: PodcastNotificationSettingsModel?
  let notificationOffer: any PodcastNotificationOfferMarking
  /// The selected show itself is carried through so the destination can paint its first frame
  /// without a synchronous metadata lookup.
  let onSelectShow: (ItemSummary) -> Void
  /// A show tile tapped under the Downloads filter opens the show on its downloaded episodes,
  /// matching Home's and Library's downloaded-podcast deep link.
  let onSelectDownloadedShow: (ItemSummary) -> Void
  /// Every cross-show episode surface opens the episode card instead of pushing the show. The
  /// continue-listening card and the latest-episode row both resolve here.
  let onSelectEpisode: (String, String) -> Void
  /// Opens the same podcast-filtered detail lists as the matching headings on Home.
  let finishedReader: (any RecentlyFinishedReading)?
  let onOpenFinished: () -> Void
  @State var finished = FinishedResults()
  /// Recent-release counts on show covers. Nil reader or preference draws no badges.
  let episodeBadgeReader: (any PodcastShowActivityReading)?
  let episodeBadgePreference: PodcastEpisodeBadgePreference?
  @State var episodeBadgeCounts = PodcastEpisodeBadgeCounts()
  /// The connected Your Shows layout, shared with the pushed page. Nil draws `.standard`.
  let layout: PodcastShowGridDensityStore?
  /// Followed shows' full counts for List rows; read only while a row states them.
  let libraryActivityReader: (any NativePodcastShowsReading)?
  @State var libraryActivity: [String: NativePodcastShowsSnapshot.Activity]?
  let onOpenContinueListening: () -> Void
  let onOpenLatestEpisodes: () -> Void
  /// The one Your Shows heading forwards to the shell. The shell chooses the initial source from
  /// the currently followed collection while the destination still preserves the route token.
  let onOpenShows: () -> Void
  let onAddFeed: () -> Void
  /// A smart list's row opens its screen; the section heading opens Edit Smart Lists.
  let onOpenSmartList: (Int64) -> Void
  let onOpenSmartLists: () -> Void
  let onSearch: (String) -> Void
  /// The one-time introduction sheet's seen marker; the harness passes an already-seen value.
  let introduction: any PodcastIntroductionMarking
  /// The podcasts-only onboarding sheet's shell inputs. Nil in the connected app, where it never
  /// presents; the mode is this value's presence, never a preference read in a view.
  let bringYourShows: BringYourShowsContent?
  /// The onboarding sheet's own seen marker, device-local like the introduction's.
  let bringYourShowsMarker: any BringYourShowsMarking
  /// The podcasts-only Home hides the All / Your Shows / Downloaded chips: its tabs
  /// already separate those, and the filter stays `.all`. The connected Podcasts tab keeps them.
  let hidesFilterPicker: Bool
  /// "Podcasts" on the connected tab, "Home" in the mode.
  let navigationTitle: String
  /// The mode's Listening Stats card. Drawn after the root's own sections, so the connected
  /// app's stored section order never gains a case. Nil on the connected tab.
  let listeningStats: PodcastsListeningStats?
  /// The podcasts-only Home: it alone draws Saved for Later, and reads its own
  /// section preferences. `PodcastsView` has no tab set, so this is the mode's signal for
  /// sections (`bringYourShows` is the mode's signal for onboarding).
  let isPodcastsOnly: Bool
  let feedRefreshFailed: Bool
  /// Refreshes followed feeds and answers whether the pass failed outright.
  let refreshFeeds: @MainActor () async -> Bool
  @State var retryingFeeds = false
  /// Set by a pull or Retry whose feed pass failed; cleared by the next that succeeds, or when a
  /// later automatic pass succeeds.
  @State var pulledFeedRefreshFailed = false
  /// Up Next's inputs, on both the connected Podcasts tab and the mode's Home. The whole queue,
  /// books included: it is the listener's one queue, and the sheet it opens is the player's.
  let upNext: PodcastsUpNext?
  /// Saved for Later's heading route; the shell owns navigation.
  let onOpenSavedForLater: () -> Void
  /// The mode's caught-up state selects the Library tab; the shell owns tab selection.
  let onOpenLibrary: () -> Void

  @Environment(\.displayScale) var displayScale
  @Environment(\.accessibilityReduceMotion) var reduceMotion
  @Environment(\.dynamicTypeSize) var dynamicTypeSize
  @ScaledMetric(relativeTo: .body) var episodeTextWidth = PodcastsViewPresentation.episodeTextWidth
  @Environment(\.horizontalSizeClass) var horizontalSizeClass
  /// Nil where smart lists are not composed; the section then never draws.
  @Environment(\.smartLists) var smartLists
  @State var smartListEditorRequest: SmartListEditorRequest?
  /// The mode's all-hidden state opens its section settings here, over Home.
  @State var isEditingHomeSections = false
  @State var filter: PodcastsViewPresentation.Filter = .all
  @State private var deferredRSSDownloads = DeferredModel<RSSDownloadsModel>()
  @State var homeWashProvider: HomeWashProvider
  @State var artworkPrefetchController = HomeArtworkPrefetchController()
  @State var availableWidth: CGFloat = 0
  /// Decides and hosts Bring Your Shows; it owns no sheet state of its own.
  @State var bringYourShowsHost: BringYourShowsHostModel
  /// Measured because the filter row moves with Dynamic Type and the placeholder fills the rest.
  @State var filterRowHeight: CGFloat = 0
  /// Not `@AppStorage`: this is a tab root, and that invalidates on any `UserDefaults` write.
  /// See `HomeSectionPreferencesStore`.
  let sectionPreferences = HomeSectionPreferencesStore.shared
  /// Which All-layout sections show and in what order; the continuation-card preference above
  /// stays on Home's store.
  let rootSectionPreferences: PodcastsSectionPreferencesStore

  static let cardSize: CGFloat = HomeView.cardCoverSize

  /// The one inset every regular-width section of this screen shares. See
  /// `PodcastsViewPresentation.pageColumnInset` for why the root does not use
  /// `boundedRowHorizontalInset`'s own centering, which applies only to the podcast show detail
  /// screen.
  var pageColumnInset: CGFloat {
    PodcastsViewPresentation.pageColumnInset(
      availableWidth: availableWidth, horizontalSizeClass: horizontalSizeClass)
  }

  /// The width inside `pageColumnInset` on both edges. Episode columns, the shows grid, and the
  /// preview limit all derive from this one value.
  var pageColumnWidth: CGFloat {
    PodcastsViewPresentation.pageColumnWidth(
      availableWidth: availableWidth, horizontalSizeClass: horizontalSizeClass)
  }

  init(
    listeningModel: HomeModel,
    latestModel: HomeMoreModel,
    showsModel: PodcastShowsModel,
    nativeShowsModel: NativePodcastShowsModel,
    hasIncludedPodcastLibrary: Bool,
    nativeSubscriptionsEnabled: Bool,
    rssDownloadsReading: any RSSDownloadsReading = NoOpRSSDownloadsReading(),
    downloadIntents: any DownloadIntents = NoOpDownloadIntents(),
    coverClient: any ArtworkServing,
    paletteService: CoverPaletteService,
    downloadStatus: DownloadStatusStore,
    playback: PlaybackModel,
    actions: ItemActionsModel,
    notificationModel: PodcastNotificationSettingsModel? = nil,
    notificationOffer: any PodcastNotificationOfferMarking = PodcastNotificationOfferPreference(
      defaults: UserDefaults.standard),
    onSelectShow: @escaping (ItemSummary) -> Void,
    onSelectDownloadedShow: @escaping (ItemSummary) -> Void,
    onSelectEpisode: @escaping (String, String) -> Void,
    finishedReader: (any RecentlyFinishedReading)? = nil,
    onOpenFinished: @escaping () -> Void = {},
    episodeBadgeReader: (any PodcastShowActivityReading)? = nil,
    episodeBadgePreference: PodcastEpisodeBadgePreference? = nil,
    layout: PodcastShowGridDensityStore? = nil,
    libraryActivityReader: (any NativePodcastShowsReading)? = nil,
    onOpenContinueListening: @escaping () -> Void,
    onOpenLatestEpisodes: @escaping () -> Void,
    onOpenShows: @escaping () -> Void,
    onAddFeed: @escaping () -> Void,
    onOpenSmartList: @escaping (Int64) -> Void = { _ in },
    onOpenSmartLists: @escaping () -> Void = {},
    onSearch: @escaping (String) -> Void,
    introduction: any PodcastIntroductionMarking = PodcastIntroductionPreference(
      defaults: UserDefaults.standard),
    bringYourShows: BringYourShowsContent? = nil,
    bringYourShowsMarker: any BringYourShowsMarking = BringYourShowsPreference(
      defaults: UserDefaults.standard),
    hidesFilterPicker: Bool = false,
    navigationTitle: String = "Podcasts",
    listeningStats: PodcastsListeningStats? = nil,
    isPodcastsOnly: Bool = false,
    feedRefreshFailed: Bool = false,
    refreshFeeds: @escaping @MainActor () async -> Bool = { false },
    upNext: PodcastsUpNext? = nil,
    onOpenSavedForLater: @escaping () -> Void = {},
    onOpenLibrary: @escaping () -> Void = {}
  ) {
    _listeningModel = Bindable(listeningModel)
    _latestModel = Bindable(latestModel)
    _showsModel = Bindable(showsModel)
    _nativeShowsModel = Bindable(nativeShowsModel)
    self.hasIncludedPodcastLibrary = hasIncludedPodcastLibrary
    self.nativeSubscriptionsEnabled = nativeSubscriptionsEnabled
    self.rssDownloadsReading = rssDownloadsReading
    self.downloadIntents = downloadIntents
    self.coverClient = coverClient
    self.paletteService = paletteService
    self.downloadStatus = downloadStatus
    self.playback = playback
    self.actions = actions
    self.notificationModel = notificationModel
    self.notificationOffer = notificationOffer
    self.onSelectShow = onSelectShow
    self.onSelectDownloadedShow = onSelectDownloadedShow
    self.onSelectEpisode = onSelectEpisode
    self.finishedReader = finishedReader
    self.onOpenFinished = onOpenFinished
    self.episodeBadgeReader = episodeBadgeReader
    self.episodeBadgePreference = episodeBadgePreference
    self.layout = layout
    self.libraryActivityReader = libraryActivityReader
    self.onOpenContinueListening = onOpenContinueListening
    self.onOpenLatestEpisodes = onOpenLatestEpisodes
    self.onOpenShows = onOpenShows
    self.onAddFeed = onAddFeed
    self.onOpenSmartList = onOpenSmartList
    self.onOpenSmartLists = onOpenSmartLists
    self.onSearch = onSearch
    self.introduction = introduction
    self.bringYourShows = bringYourShows
    self.bringYourShowsMarker = bringYourShowsMarker
    self.hidesFilterPicker = hidesFilterPicker
    self.navigationTitle = navigationTitle
    self.listeningStats = listeningStats
    self.isPodcastsOnly = isPodcastsOnly
    self.feedRefreshFailed = feedRefreshFailed
    self.refreshFeeds = refreshFeeds
    self.upNext = upNext
    self.onOpenSavedForLater = onOpenSavedForLater
    self.onOpenLibrary = onOpenLibrary
    rootSectionPreferences = PodcastsSectionPreferencesStore.shared(
      for: isPodcastsOnly ? .podcastsOnly : .connected)
    _bringYourShowsHost = State(
      initialValue: BringYourShowsHostModel(
        isPodcastsOnly: bringYourShows != nil,
        marker: bringYourShowsMarker,
        introduction: introduction))
    _homeWashProvider = State(
      initialValue: HomeWashProvider(
        service: paletteService,
        displaySize: Self.cardSize, displayScale: 1, artworkRole: .homeCard))
  }

  var body: some View {
    #if DEBUG
      let _ = renderProbe?.count("PodcastsView")
    #endif
    CleanRoomPerformanceSignposts.withInterval("PodcastsView.body") {
      content
        .itemActionErrorAlert(actions)
        .safeAreaInset(edge: .bottom) { EpisodeArchiveNotice() }
        .smartListEditorSheet(request: $smartListEditorRequest)
        .sheet(isPresented: $isEditingHomeSections) {
          NavigationStack {
            PodcastsSettingsView(scope: rootSectionScope)
              .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                  Button(PodcastsViewPresentation.doneEditingSectionsTitle) {
                    isEditingHomeSections = false
                  }
                }
              }
          }
          .adaptiveSheetPresentation(role: .large)
        }
        .navigationTitle(navigationTitle)
        .modifier(FinishedObservation(results: finished, reader: finishedReader, request: finishedRequest))
        .modifier(
          PodcastEpisodeBadgeObservation(
            counts: episodeBadgeCounts, reader: episodeBadgeReader, preference: episodeBadgePreference,
            isVisible: PodcastsViewPresentation.showsEpisodeBadges(filter: filter))
        )
        .modifier(
          PodcastLibraryActivityObservation(
            counts: $libraryActivity, reader: libraryActivityReader,
            isActive: PodcastsViewPresentation.showRowsReadLibraryActivity(
              density: showsDensity, filter: filter))
        )
        // Add Podcast is declared by the shell (`LibraryShellPresentation.rootToolbarTrailingOrder`),
        // not here: two `.toolbar` declarations at two levels leave neither one deciding their
        // relative order. `onAddFeed` is still used by the empty state below.
        .refreshable { await refreshPodcasts() }
        // Following from Home can dismiss a sheet without a tab or foreground transition.
        .onChange(of: followedShowCount) { previous, current in
          guard isPodcastsOnly, let previous, let current, current > previous,
            latestModel.podcastEpisodes.isEmpty
          else { return }
          Task { await refreshPodcasts() }
        }
        .task(id: showsListeningStats) { await followListeningStats() }
        .onDisappear {
          homeWashProvider.retireAllScrollSources()
          artworkPrefetchController.cancelAll()
        }
        .podcastIntroduction(
          marking: introduction, nativeSubscriptionsEnabled: nativeSubscriptionsEnabled,
          hasServerAccount: hasIncludedPodcastLibrary,
          isSuppressed: bringYourShows != nil
        )
        .bringYourShows(
          host: bringYourShowsHost, content: bringYourShows,
          followedShowCount: followedShowCount)
    }
  }

  /// The pull and the feed-failure Retry. Server and feeds run side by side, so the spinner lasts
  /// as long as the slower of the two.
  func refreshPodcasts() async {
    let sources = PodcastsViewPresentation.pullToRefreshSources(
      isPodcastsOnly: isPodcastsOnly, nativeSubscriptionsEnabled: nativeSubscriptionsEnabled)
    async let server: Void = Self.refreshServer(listeningModel, if: sources.server)
    if sources.feeds { await refreshFollowedFeeds() }
    await server
  }

  private static func refreshServer(_ model: HomeModel, if wanted: Bool) async {
    guard wanted else { return }
    await model.refresh()
  }

  private func refreshFollowedFeeds() async {
    guard !retryingFeeds else { return }
    retryingFeeds = true
    defer { retryingFeeds = false }
    pulledFeedRefreshFailed = await refreshFeeds()
  }

  private var rssDownloadsModel: RSSDownloadsModel {
    deferredRSSDownloads.resolve {
      RSSDownloadsModel(reading: rssDownloadsReading, downloadIntents: downloadIntents)
    }
  }

  @ViewBuilder
  func filterContent(
    shows: [ItemSummary], totalShowCount: Int, showsSectionIsReachable: Bool
  ) -> some View {
    switch filter {
    case .all:
      // One eager child of the lazy page, as Home's page is eager: every section here is a capped
      // preview, and a lazy page rebuilds a section that left range when it scrolls back.
      VStack(alignment: .leading, spacing: 0) {
        allContent(
          shows: shows, totalShowCount: totalShowCount,
          showsSectionIsReachable: showsSectionIsReachable)
      }
    case .yourShows:
      if showsSectionIsReachable {
        showsGridSection(
          title: PodcastsViewPresentation.showsSectionTitle,
          onSelect: onOpenShows, shows: shows, totalShowCount: totalShowCount, isFirst: true)
      }
    case .downloaded:
      if downloadedShows.isEmpty == false {
        showsSection(downloadedShows)
          .padding(.vertical, WhirrSpacing.medium)
      }
    }
  }

  /// Home's own shelf, so the two Continue Listening rails cannot drift apart. Its heading's
  /// route is `.podcastContinueListening` by construction; the shell's callback owns navigation.
  private func continueListeningShelf(_ section: HomeViewPresentation.Section) -> some View {
    HomeShelfView(
      section: section,
      selectedFilter: .podcasts,
      context: shelfCardContext,
      artworkPrefetchController: artworkPrefetchController,
      displayScale: displayScale,
      reduceMotion: reduceMotion,
      horizontalInset: pageColumnInset,
      onOpenSection: { _ in onOpenContinueListening() })
  }

  @ViewBuilder
  private func allContent(
    shows: [ItemSummary], totalShowCount: Int, showsSectionIsReachable: Bool
  ) -> some View {
    let drawn = drawnRootSections(showsSectionIsReachable: showsSectionIsReachable)

    ForEach(Array(drawn.enumerated()), id: \.element) { index, section in
      switch section {
      case .recentlyFinished:
        recentlyFinishedSection(isFirst: index == 0)
      case .upNext:
        upNextSection(isFirst: index == 0)
      case .savedForLater:
        savedForLaterSection(isFirst: index == 0)
      case .continueListening:
        if let shelf = PodcastsViewPresentation.continueListeningSection(continueListeningItems) {
          continueListeningShelf(shelf)
            .padding(.top, HomePodcastsBrowseLayout.shelfTopSpacing(isFirst: index == 0))
        }
      case .latestEpisodes:
        BrowseSectionHeaderView(
          title: HomeCopy.latestEpisodesTitle,
          accessibilityHint: HomeCopy.detailHint(section: .newEpisodes, filter: .podcasts),
          onSelect: onOpenLatestEpisodes
        )
        .padding(.horizontal, latestEpisodeInset)
        .padding(.top, HomePodcastsBrowseLayout.shelfTopSpacing(isFirst: index == 0))
        .padding(.bottom, HomePodcastsBrowseLayout.headerToContentSpacing)

        latestEpisodesSection
      case .smartLists:
        smartListsSection(isFirst: index == 0)
      case .yourShows:
        showsGridSection(
          title: PodcastsViewPresentation.showsSectionTitle,
          onSelect: onOpenShows, shows: shows, totalShowCount: totalShowCount,
          isFirst: index == 0)
      }
    }
  }

  /// The sections that will draw: visible, in scope, and with something to show.
  func drawnRootSections(showsSectionIsReachable: Bool) -> [PodcastsRootSection] {
    PodcastsViewPresentation.drawnRootSections(
      visible: visibleRootSections,
      hasContinueListening: continueListeningItems.isEmpty == false,
      hasLatestEpisodes: latestModel.podcastEpisodes.isEmpty == false,
      hasSmartLists: smartListsSectionIsDrawn(showsSectionIsReachable: showsSectionIsReachable),
      hasUpNext: upNextRows.isEmpty == false,
      hasSavedForLater: listeningModel.savedForLater.isEmpty == false,
      hasRecentlyFinished: finishedEntries.isEmpty == false,
      showsSectionIsReachable: showsSectionIsReachable,
      scope: rootSectionScope)
  }

  var filterPicker: some View {
    MediaFilterPicker(
      title: PodcastsViewPresentation.Filter.title,
      labels: PodcastsViewPresentation.Filter.allCases.map(\.label),
      selectedIndex: PodcastsViewPresentation.Filter.allCases.firstIndex(of: filter) ?? 0,
      style: .chips,
      onSelect: { index in
        guard PodcastsViewPresentation.Filter.allCases.indices.contains(index) else { return }
        filter = PodcastsViewPresentation.Filter.allCases[index]
      }
    )
    // The chip strip already carries `WhirrSpacing.medium` internally (`MediaFilterPicker`'s own
    // `.chips` layout); only the page inset's excess over that base margin belongs out here, so the
    // chips' visible edge matches every other section's without double-padding the common case.
    .padding(.horizontal, pageColumnInset - WhirrSpacing.medium)
    .padding(.bottom, HomePodcastsBrowseLayout.filterBottomSpacing)
    .accessibilityIdentifier(PodcastAccessibilityID.filterPicker)
  }

  @ViewBuilder
  func placeholderView(
    _ placeholder: PodcastsViewPresentation.Placeholder,
    filter: PodcastsViewPresentation.Filter
  ) -> some View {
    switch placeholder {
    case .loading:
      LoadingStateView(message: "Loading podcasts…")
    case .empty:
      let content = emptyStateContent(for: filter)
      // Add Podcast's idle state leads with the genre chips, so the second action is that sheet.
      EmptyStateView(
        title: content.title, message: content.message, systemImage: content.systemImage,
        actionLabel: content.actionLabel,
        action: content.actionLabel == nil ? nil : emptyStateAction,
        secondaryActionLabel: content.secondaryActionLabel,
        secondaryAction: content.secondaryActionLabel == nil ? nil : onAddFeed)
    case .caughtUp:
      modeEmptyState(PodcastsViewPresentation.caughtUpEmptyState, action: onOpenLibrary)
    case .allSectionsHidden:
      modeEmptyState(PodcastsViewPresentation.allSectionsHiddenEmptyState) {
        isEditingHomeSections = true
      }
    case .error(let action):
      EmptyStateView(
        title: "Couldn't Load Podcasts", message: PodcastShowsCopy.error,
        systemImage: "exclamationmark.triangle", actionLabel: action.label
      ) {
        switch action {
        case .retry:
          Task { await refreshPodcasts() }
        }
      }
    }
  }

  private func modeEmptyState(
    _ content: PodcastsViewPresentation.EmptyStateContent, action: @escaping () -> Void
  ) -> some View {
    EmptyStateView(
      title: content.title, message: content.message, systemImage: content.systemImage,
      actionLabel: content.actionLabel, action: action)
  }

  func emptyStateContent(
    for filter: PodcastsViewPresentation.Filter
  ) -> PodcastsViewPresentation.EmptyStateContent {
    PodcastsViewPresentation.emptyState(
      for: filter, nativeSubscriptionsEnabled: nativeSubscriptionsEnabled,
      isPodcastsOnly: isPodcastsOnly)
  }

  /// Home's empty state reopens Bring Your Shows in the mode and keeps Add Podcast in the
  /// connected app. The decision is presentation's; this property only picks the closure.
  private var emptyStateAction: () -> Void {
    switch BringYourShowsPresentation.homeEmptyStateAction(isPodcastsOnly: bringYourShows != nil) {
    case .addPodcast: return onAddFeed
    case .bringYourShows: return { bringYourShowsHost.openFromHome() }
    }
  }

  /// Nil while the followed-shows projection loads: an unread collection must not read as empty
  /// and trigger onboarding for a listener who follows shows.
  var followedShowCount: Int? {
    switch nativeShowsModel.state {
    case .loading: nil
    case .empty: 0
    case .loaded(let snapshot): snapshot.shows.count
    }
  }

  private var shows: [ItemSummary] {
    PodcastsViewPresentation.shows(in: showsModel.state)
  }

  var nativeShows: [ItemSummary] { nativeShowsModel.shows }

  var visibleServerShows: [ItemSummary] {
    guard
      PodcastsViewPresentation.showsServerSection(
        hasIncludedPodcastLibrary: hasIncludedPodcastLibrary, serverShows: shows)
    else { return [] }
    return shows
  }

  var downloadedShows: [ItemSummary] {
    PodcastsViewPresentation.downloadedShows(
      serverShows: shows,
      nativeShows: nativeShows,
      downloadedServerIDs: downloadStatus.downloadedPodcastItemIDs,
      downloadedNativeFeedIDs: downloadedRSSFeedIDs)
  }

  /// The RSS observer is dormant until Downloads is selected, and remains dormant altogether when
  /// native subscriptions are disabled. `||` and the guard short-circuit resolution.
  var rssDownloadsHaveLoaded: Bool {
    filter != .downloaded || nativeSubscriptionsEnabled == false || rssDownloadsModel.hasLoaded
  }

  private var downloadedRSSFeedIDs: Set<Int64> {
    guard filter == .downloaded, nativeSubscriptionsEnabled else { return [] }
    return Set(rssDownloadsModel.feeds.map(\.id))
  }
}
