import ABSApi
import AppModel
import DesignSystem
import Persistence
import PlayerCore
import ReaderCore
import SwiftUI
import SyncEngine

extension LibraryShellView {
  /// The layout the connected Podcasts root and its pushed Your Shows page share. Podcasts-only
  /// mode's choice lives on its Library tab, beside Hide Caught Up, so its Home and pushed pages
  /// stay Standard.
  var connectedShowsLayout: PodcastShowGridDensityStore? {
    navigation.tabSet == .connected ? connectedShowGridDensityStore : nil
  }

  /// One section's stack. `navigationDestination` resolves pushed routes for every section
  /// identically, so a deep link into any tab lands on the same screen it would by tapping.
  func section<Root: View>(
    _ section: NavigationModel.Section,
    @ViewBuilder content: () -> Root
  ) -> some View {
    NavigationStack(path: pathBinding(for: section)) {
      content()
        .toolbarTitleDisplayMode(
          LibraryShellPresentation.hidesRootTitle(in: section)
            ? .inline
            : LibraryShellPresentation.usesInlineLargeTitle(in: section) ? .inlineLarge : .automatic
        )
        .toolbar(removing: LibraryShellPresentation.hidesRootTitle(in: section) ? .title : nil)
        .toolbar {
          rootToolbar(for: section)
        }
        .navigationDestination(for: NavigationModel.Route.self) { route in
          PushedRouteScreen(route: route) {
            destination(for: route, in: section)
          }
        }
    }
    // Keep Undo available after a card closes, including over search and smart lists.
    .safeAreaInset(edge: .bottom, spacing: 0) { EpisodeArchiveNotice() }
    // Keep the sidebar selection colour out of the screens and their toolbars.
    .tint(AppChrome.tint)
    .modifier(TabPlacementReader(selection: $tabPlacement))
    .id(LibraryShellPresentation.navigationStackIdentity(for: section))
    .onChange(of: navigation[pathFor: section], initial: true) { _, path in
      // A path change is the authoritative signal that a route was removed or replaced. A
      // destination's `onDisappear` also fires when a child is pushed or a tab is switched, so it
      // cannot own source retirement.
      bookZoomRegistry.reconcile(section: section, path: path)
    }
  }

  @ViewBuilder
  private func destination(for route: NavigationModel.Route, in section: NavigationModel.Section) -> some View {
    switch route {
    case .itemDetail(let itemID, let seed):
      let path = navigation[pathFor: section]
      itemDetailDestination(
        itemID: itemID,
        seed: seed,
        transitionSource: path.last == route
          ? bookZoomRegistry.sourceForDestination(
            section: section, path: path, route: route)?.source
          : nil)
    case .podcastShow(let itemID, let filter, let seed):
      podcastShowDestination(itemID: itemID, filter: filter, seed: seed)
    case .homeMore(let section, let filter):
      homeMoreDestination(section: section, filter: filter)
    case .podcastGenre(let genre):
      PodcastGenreView(
        genre: genre, model: searchDiscovery, artworkClient: dependencies.coverClient,
        paletteService: dependencies.paletteService,
        openShow: { navigation.navigate(to: .podcastShow(itemID: $0)) })
    case .podcastShows, .nativePodcastShows:
      showsDestination(route: route)
    case .storage:
      downloadsDestination(filter: .all)
    case .resolutionCenter:
      ResolutionCenterView(access: dependencies.resolutionCenterAccess, coverClient: dependencies.coverClient)
    // Entity links open the complete shelf, independently of the active tab's filter.
    // Keep the root filters intact so returning to browsing restores the same list.
    case .author(let id, let libraryID, let seed):
      creatorDestination(.author(id: id, libraryID: libraryID), seed: seed)
    case .series(let id, let libraryID, let seed):
      creatorDestination(.series(id: id, libraryID: libraryID), seed: seed)
    case .authorName(let name):
      creatorDestination(.authorName(name: name))
    case .seriesName(let name, let authorSeed):
      creatorDestination(.seriesName(name: name), authorSeed: authorSeed)
    case .narrator(let name):
      creatorDestination(.narrator(name: name))
    case .smartLists:
      smartListsDestination
    case .smartList(let listID):
      smartListDestination(listID: listID)
    case .podcastSettings:
      podcastSettingsDestination
    case .playbackSettings:
      PlaybackSettingsView(
        playbackRate: playbackRate,
        mode: SettingsMode(presentation: root.navigation.presentation))
    case .podcastShowSettings(let itemID, let titleSeed):
      showSettingsDestination(itemID: itemID, titleSeed: titleSeed)
    case .libraryCollection(let kind, let serverID, let libraryID):
      collectionDestination(kind: kind, serverID: serverID, libraryID: libraryID)
    }
  }

  private func podcastShowDestination(itemID: String, filter: PodcastEpisodeFilter, seed: ItemSummary?) -> some View {
    PodcastShowView(
      itemID: itemID,
      seed: seed,
      library: dependencies.library,
      nativePodcastShowsReading: dependencies.nativePodcastShowsReading,
      coverClient: dependencies.coverClient,
      paletteService: dependencies.paletteService,
      followedShowArtworkSources: followedShowArtworkSources,
      playback: playback,
      makeModel: { makePodcastShowModel(itemID, filter) },
      onSearch: showSearch,
      onPresentEpisode: { navigation.presentEpisode($0) },
      onOpenShowSettings: { title in
        navigation.navigate(
          to: PodcastShowViewPresentation.showSettingsDestination(
            itemID: itemID, titleSeed: title))
      }
    )
    .onDisappear { artworkPreflight.destinationDisappeared(itemID: itemID) }
  }

  @ViewBuilder
  private func homeMoreDestination(section: HomeMoreSection, filter: MediaFilter) -> some View {
    if section == .recentlyFinished, let reader = homeModel.finishedReader {
      // The podcasts-only mode has no setting to turn its followed shows off.
      RecentlyFinishedView(
        reader: reader, filter: filter,
        includeRSS: root.nativeSubscriptionsEnabled || navigation.tabSet == .podcastsOnly,
        coverClient: dependencies.coverClient, paletteService: dependencies.paletteService,
        downloadStatus: downloadStatus, actions: actions, playback: playback,
        onSelectItem: {
          select($0, artworkRole: .libraryThumbnail, displaySize: WhirrMetric.thumbnailCoverSize)
        },
        onPresentReader: presentReader, onSelectEpisode: selectEpisode, onSearch: showSearch)
    } else if section == .savedForLater {
      savedForLaterDestination(filter: filter)
    } else if section == .listeningStats {
      ListeningStatsView(
        model: listeningStatsModel,
        nativePodcastsEnabled: root.nativeSubscriptionsEnabled,
        coverClient: dependencies.coverClient,
        catalogued: { dependencies.library.currentItemDetail(itemId: $0) },
        nativeShows: dependencies.nativePodcastShowsReading,
        onSelectItem: { item in
          select(
            item, artworkRole: .libraryThumbnail,
            displaySize: WhirrMetric.thumbnailCoverSize)
        })
    } else if section == .smartLists {
      // Home opens `.smartLists` itself; this is a restored path that names the section.
      smartListsDestination
    } else if section == .downloaded {
      downloadsDestination(filter: filter)
    } else {
      HomeMoreView(
        section: section,
        filter: filter,
        makeModel: {
          section == .newEpisodes
            ? podcastLatestModel
            : makeHomeMoreModel(section, filter)
        },
        coverClient: dependencies.coverClient,
        paletteService: dependencies.paletteService,
        downloadStatus: downloadStatus,
        actions: actions,
        playback: playback,
        onSelectItem: { item in
          select(
            item, artworkRole: .libraryThumbnail,
            displaySize: WhirrMetric.thumbnailCoverSize)
        },
        onPresentReader: presentReader,
        onResumeListening: resumeListening,
        onSelectDownloadedPodcast: { item in
          navigation.navigate(
            to: PodcastNavigationPresentation.route(
              item: item, podcastFilter: .downloaded))
        },
        onSelectEpisode: selectEpisode,
        onSearch: showSearch)
    }
  }

  private func showsDestination(route: NavigationModel.Route) -> some View {
    PodcastShowsHostView(
      model: podcastShowsOrderedModel,
      nativeModel: nativePodcastShowsModel,
      originatingRoute: route,
      nativeSubscriptionsEnabled: root.nativeSubscriptionsEnabled,
      coverClient: dependencies.coverClient,
      paletteService: dependencies.paletteService,
      playback: playback,
      actions: actions,
      onSelectShow: {
        navigation.navigate(to: PodcastNavigationPresentation.route(item: $0))
      },
      onSearch: showSearch,
      layout: connectedShowsLayout,
      episodeBadgeReader: dependencies.podcastShowActivityReading,
      libraryActivityReader: dependencies.nativePodcastShowsReading,
      episodeBadgePreference: episodeBadgePreference,
      onNativeOriginDisabled: truncateNativeShowsDestination)
  }

  private func creatorDestination(
    _ target: AuthorSeriesModel.Target, seed: AuthorSeriesDestinationSeed? = nil, authorSeed: String? = nil
  ) -> some View {
    AuthorSeriesView(
      makeModel: {
        AuthorSeriesModel(
          target: target, reading: dependencies.authorSeriesReading,
          library: dependencies.library, filters: .unfiltered, seed: seed)
      },
      authorSeed: authorSeed,
      coverClient: dependencies.coverClient,
      paletteService: dependencies.paletteService,
      finishedStatus: finishedStatus,
      playback: playback,
      actions: actions,
      onSelectItem: { item, artworkRole, displaySize in
        select(item, artworkRole: artworkRole, displaySize: displaySize)
      },
      onPresentReader: presentReader,
      onSearch: showSearch,
      onOpenCreator: { navigation.navigate(to: $0) })
  }

  @ViewBuilder
  private var smartListsDestination: some View {
    if let smartLists {
      EditSmartListsView(
        access: smartLists, coverClient: dependencies.coverClient,
        onOpenList: { navigation.navigate(to: .smartList(id: $0)) })
    }
  }

  @ViewBuilder
  private func smartListDestination(listID: Int64) -> some View {
    if let smartLists {
      SmartListView(
        listID: listID,
        access: smartLists,
        coverClient: dependencies.coverClient,
        paletteService: dependencies.paletteService,
        downloadStatus: downloadStatus,
        playback: playback,
        actions: actions,
        onSelectEpisode: { itemID, episodeID, context in
          navigation.presentEpisode(
            .init(itemID: itemID, episodeID: episodeID, listContext: context))
        },
        onOpenShow: { navigation.navigate(to: PodcastNavigationPresentation.route(item: $0)) },
        onSearch: showSearch)
    }
  }

  private var podcastSettingsDestination: some View {
    PodcastSettingsView(
      reading: dependencies.podcastSettingsReading, writing: dependencies.podcastSettingsWriting,
      podcastReading: dependencies.podcastReading, podcastRefreshing: dependencies.podcastRefreshing,
      playbackRate: playbackRate, playback: playback,
      nativeSubscriptionsReading: dependencies.nativePodcastSubscriptionsReading,
      nativeSubscriptionsWriting: dependencies.nativePodcastSubscriptionsWriting,
      notificationModel: podcastNotificationSettingsModel,
      nativeFeedManaging: dependencies.nativeFeedManaging,
      nativeShowsReading: dependencies.nativePodcastShowsReading,
      subscriptionOPMLModel: subscriptionOPMLModel,
      listeningStatsModel: listeningStatsModel,
      serverMutationCapability: dependencies.serverPodcastMutationCapabilityReading,
      automationSettingsWriting: dependencies.serverPodcastAutomationSettingsWriting,
      mode: SettingsMode(presentation: root.navigation.presentation))
  }

  private func showSettingsDestination(itemID: String, titleSeed: String?) -> some View {
    PodcastShowSettingsView(
      itemID: itemID, titleSeed: titleSeed, reading: dependencies.podcastSettingsReading,
      writing: dependencies.podcastSettingsWriting, podcastReading: dependencies.podcastReading,
      podcastRefreshing: dependencies.podcastRefreshing, playbackRate: playbackRate,
      nativeFeedManaging: dependencies.nativeFeedManaging,
      nativeShowsReading: dependencies.nativePodcastShowsReading,
      notificationModel: podcastNotificationSettingsModel,
      serverMutationCapability: dependencies.serverPodcastMutationCapabilityReading,
      automationSettingsWriting: dependencies.serverPodcastAutomationSettingsWriting)
  }

  private func collectionDestination(kind: LibraryCollectionListKind, serverID: String, libraryID: String) -> some View
  {
    LibraryCollectionView(
      kind: kind,
      makeModel: {
        LibraryCollectionModel(
          key: LibraryCollectionKey(
            serverLibraryID: libraryID, kind: kind, serverID: serverID),
          reading: dependencies.libraryCollections.reading,
          queue: dependencies.libraryCollections.queue,
          startPlayback: { [playback, listenOfferStarts] itemID, episodeID, fromStart in
            // Play Again from the start never asks; a resume goes through the offer.
            await ListenOfferStarting.startReporting(
              fromStart ? nil : listenOfferStarts, itemID: itemID, episodeID: episodeID,
              playback: playback
            ) {
              await playback.startReportingSuccess(
                itemID: itemID, episodeID: episodeID, fromStart: fromStart)
            }
          })
      },
      makePinModel: {
        PinnedListDownloadModel(
          key: LibraryCollectionKey(
            serverLibraryID: libraryID, kind: kind, serverID: serverID),
          pins: dependencies.libraryCollections.pins)
      },
      coverClient: dependencies.coverClient,
      actions: actions,
      playback: playback,
      onSelectItem: { item in
        select(
          item, artworkRole: .libraryThumbnail,
          displaySize: WhirrMetric.thumbnailCoverSize)
      },
      onSelectEpisode: selectEpisode)
  }

  /// Home's Downloads shelf and Settings' Downloads row resolve this same destination.
  /// Only the Home entry may carry its current media filter; Settings opens the complete list.
  func downloadsDestination(filter: MediaFilter) -> some View {
    DownloadsView(
      makeHomeModel: { makeHomeMoreModel(.downloaded, filter) },
      makePodcastShowModel: makePodcastShowModel,
      storageReading: dependencies.storageReading,
      rssDownloadsReading: dependencies.rssDownloadsReading,
      nativeSubscriptionsEnabled: root.nativeSubscriptionsEnabled,
      podcastsOnly: navigation.tabSet == .podcastsOnly,
      storageCeilingSummaryReading: dependencies.storageCeilingSummaryReading,
      downloadIntents: dependencies.downloadIntents,
      downloadStatus: downloadStatus,
      downloadActivity: downloadActivity,
      coverClient: dependencies.coverClient,
      paletteService: dependencies.paletteService,
      playback: playback,
      actions: actions,
      onSelectItem: { item in
        select(
          item, artworkRole: .libraryThumbnail,
          displaySize: WhirrMetric.thumbnailCoverSize)
      },
      onPresentReader: presentReader,
      onSearch: showSearch
    )
  }

  func savedForLaterDestination(filter: MediaFilter) -> some View {
    SavedForLaterView(
      makeModel: { makeSavedListModel(filter) },
      coverClient: dependencies.coverClient,
      paletteService: dependencies.paletteService,
      downloadStatus: downloadStatus,
      finishedStatus: finishedStatus,
      actions: actions,
      playback: playback,
      onSelectItem: { item in
        select(
          item, artworkRole: .libraryThumbnail,
          displaySize: WhirrMetric.thumbnailCoverSize)
      },
      onPresentReader: presentReader,
      onSelectEpisode: selectEpisode,
      onSearch: showSearch,
      showsMediaFilter: content.browseModel != nil)
  }

}

/// Only the content inside the adaptive TabView receives its resolved placement.
private struct TabPlacementReader: ViewModifier {
  @Environment(\.tabBarPlacement) private var placement
  @Binding var selection: TabBarPlacement?

  func body(content: Content) -> some View {
    content.onChange(of: placement, initial: true) { _, value in
      if let value, selection != value { selection = value }
    }
  }
}

/// What every pushed screen takes from its route, whatever it draws.
struct PushedRouteScreen<Content: View>: View {
  let route: NavigationModel.Route
  @ViewBuilder let content: Content

  var body: some View {
    // The title mode comes from the route, so no screen inherits the bar of the one it was pushed
    // from: a bar that changes mode mid-push re-lays-out under the incoming title.
    Group { content }
      .toolbarTitleDisplayMode(
        LibraryShellPresentation.titleDisplayMode(for: route).toolbarTitleDisplayMode
      )
      // Opening from Spotlight, Siri or a deep link replaces the whole path. `NavigationStack` then
      // keeps the `@State` of a screen of the same kind at the same depth, and `DeferredModel`
      // goes on returning the previous author's or book's model. Route equality ignores seeds.
      .id(route)
  }
}
