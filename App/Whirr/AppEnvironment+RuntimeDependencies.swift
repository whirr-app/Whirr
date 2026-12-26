import ABSApi
import AppModel
import Foundation
import Persistence
import PodcastFeeds
import SyncEngine

extension AppEnvironment {
  /// The runtime graph's `AppDependencies`, the counterpart of
  /// `makeSetupDependencies`/`makeRemovalDependencies`. Every service is composed by the caller;
  /// this only routes them into their slots.
  ///
  /// Unlike those two graphs, this one builds through the full `init` rather than
  /// `AppDependencies.platform`: every runtime-owned slot is non-defaulted, so a live service
  /// added or dropped here is a compile error rather than a silent no-op.
  ///
  /// `audiobookshelf` is the one optional context. Nil is podcasts-only: every Audiobookshelf-only
  /// slot gets a named no-op and every other slot is built exactly as the connected app builds it.
  @MainActor
  static func makeRuntimeDependencies(
    database: AppDatabase,
    accountDAO: AccountDAO,
    hardware: PlaybackHardware,
    lifecycle: ScenePhaseAppLifecycle,
    diagnosticsStore: DiagnosticsStore,
    networkConditions: NetworkConditionsReducer,
    accountLifecycle: any AccountLifecycle,
    audiobookshelf: AudiobookshelfContext?,
    libraryReading: DefaultLibraryReading,
    removalIsPending: Bool,
    podcastsOnlyModeEnabled: Bool,
    podcastServices: PodcastBackgroundRefreshHardware.SharedServices,
    playback: PlaybackComposition,
    libraryCache: LibraryCacheComposition,
    downloadAutomation: DownloadAutomationComposition,
    storageReading: any StorageReading,
    downloadFileStore: DownloadFileStore,
    downloadCoordinator: DownloadCoordinator,
    handDownloadIntents: any DownloadIntents,
    downloadPreferences: any DownloadPreferences,
    itemDetailServices: ItemDetailServicesComposition,
    rssPodcastReading: RSSPodcastReading,
    nativePodcastSubscriptions: any NativePodcastSubscriptionsReading,
    nativePodcastSubscriptionsWriting: any NativePodcastSubscriptionsWriting,
    notificationIntent: PodcastNotificationPreference,
    notificationLifecycle: RSSNotificationLifecycleCoordinator,
    itemPlaybackSettingsAccess: any (ItemPlaybackSettingsReading & ItemPlaybackSettingsWriting),
    podcastSettingsAccess: any (PodcastSettingsReading & PodcastSettingsWriting),
    trimSilencesShowSettings: RoutingTrimSilencesShowSettingsAccess?,
    nativeEpisodeServerSaveStatusReading: any NativeEpisodeServerSaveStatusReading,
    nativeEpisodeIDResolving: PersistenceNativeEpisodeIDResolver,
    librarySelectionStore: LibrarySelectionStore,
    librarySelectionDiscovery: any LibrarySelectionDiscovering,
    feedCredentialStore: KeychainFeedCredentialStore,
    sleepRewind: SleepRewindDependencies
  ) -> AppDependencies {
    let runtime = audiobookshelf?.runtime
    let services = audiobookshelf?.services
    let accountLifecycleSlot: any AccountLifecycle =
      (runtime?.accountLifecycle as (any AccountLifecycle)?) ?? accountLifecycle
    let syncSlot: any SyncCoordinating =
      (runtime?.syncEngine as (any SyncCoordinating)?) ?? SetupSyncCoordinator()
    let resolutionCenterSlot: any ResolutionCenterAccess =
      (runtime?.resolutionCenter as (any ResolutionCenterAccess)?) ?? NoOpResolutionCenterAccess()
    let podcastShowRefreshSlot: any PodcastRefreshing =
      (runtime?.podcastShowRefresh as (any PodcastRefreshing)?) ?? NoOpPodcastRefreshing()
    let authorSeriesSlot: any AuthorSeriesReading =
      (runtime?.authorSeriesService as (any AuthorSeriesReading)?) ?? NoOpAuthorSeriesReading()
    let serverAccountReadingSlot: any ServerAccountReading =
      (runtime?.serverAccountReading as (any ServerAccountReading)?) ?? NoOpServerAccountReading()
    let requestReachabilityProbe: @Sendable () -> Void
    if let services {
      requestReachabilityProbe = {
        Task { await services.serverReachabilityMonitor.triggerDetectionProbe() }
      }
    } else {
      requestReachabilityProbe = {}
    }

    let playbackSyncing = playback.playbackSyncing
    let itemProgressCoordinator = playback.itemProgressCoordinator
    let rssEpisodeStore = playback.rssEpisodeStore
    let requestFinishedDownloadDeletion = playback.requestFinishedDownloadDeletion
    let artworkCacheAccess = libraryCache.access
    let listeningQueueReading = downloadAutomation.listeningQueueReading
    let listeningQueueStoring = downloadAutomation.listeningQueueStoring
    let savedShelfStoring = downloadAutomation.savedShelfStoring
    let savedShelfReading = downloadAutomation.savedShelfReading
    let recentSearchStore = downloadAutomation.recentSearchStore
    let podcastShowOrdering = downloadAutomation.podcastShowOrdering

    let rssFeedStore = RSSFeedStore(database: database)
    return AppDependencies(
      account: accountLifecycleSlot,
      sync: syncSlot,
      library: libraryReading,
      player: hardware.player,
      playbackSync: playbackSyncing,
      reader: ReadiumEPUBRenderer(),
      networkConditions: networkConditions,
      appLifecycle: lifecycle,
      diagnostics: diagnosticsStore,
      isLibrarySelectionPending: { (try? accountDAO.fetch())?.librarySelectionMode == .pending },
      hasConfiguredIncludedLibrary: {
        guard let account = try? accountDAO.fetch(), account.librarySelectionMode != .pending,
          let accountID = account.id
        else { return false }
        return ((try? LibraryDAO(database: database).fetchIncluded(accountId: accountID)) ?? []).isEmpty == false
      },
      // Always false on this branch (a pending removal returns early from `init` into the
      // removal-only composition), but passed explicitly rather than left to the parameter
      // default, so the gate `RootModel.init` consults is visibly wired on every path.
      isRemovalPendingSynchronously: { removalIsPending },
      isPodcastsOnlyModeEnabled: podcastsOnlyModeEnabled,
      // This factory builds the connected runtime and the podcasts-only graph; both may play.
      canPlayPlayback: true,
      requestReachabilityProbe: requestReachabilityProbe,
      downloadReading: DefaultDownloadReading(database: database),
      storageReading: storageReading,
      rssDownloadsReading: DefaultRSSDownloadsReading(database: database),
      deviceStorageCapacityReading: FileSystemDeviceStorageCapacityReader(
        rootURL: downloadFileStore.rootURL),
      downloadIntents: handDownloadIntents,
      itemProgressIntents: itemProgressCoordinator,
      downloadPreferences: downloadPreferences,
      artworkCacheAccess: artworkCacheAccess,
      resolutionCenterAccess: resolutionCenterSlot,
      extrasAccess: itemDetailServices.extrasAccess,
      historyAccess: itemDetailServices.historyAccess,
      listeningStatsAccess: itemDetailServices.listeningStatsAccess,
      audioBookmarkIntents: playback.audioBookmarkCoordinator,
      // `HomeModel`'s three-section read boundary: a `ValueObservation`-backed stream against this
      // same `database`, like `DefaultDownloadReading`/`DefaultStorageReading` above, so it needs
      // no launch-time kickoff beyond construction.
      homeReading: DefaultHomeReading(database: database),
      seriesSuccessorReading: DefaultSeriesSuccessorReading(database: database),
      nativeLatestPodcastEpisodesReading: RSSLatestPodcastEpisodesReading(database: database),
      // Composed only here, in the runtime graph: the RSS tables outlive an account, but the
      // setup and account-removal graphs must keep the no-op so a signed-out shell cannot open
      // an observation against them.
      nativeContinueListeningReading: RSSContinueListeningReading(database: database),
      // One observation projects the newest account or device-owned marker. Writes route by typed
      // identity so a native start never attempts to resolve an account-owned `item` row.
      playbackBookmarkStoring: RoutingPlaybackBookmarkStoring(
        abs: DefaultPlaybackBookmarkStoring(database: database),
        rss: RSSPlaybackBookmarkStore(database: database),
        reads: MergedPlaybackBookmarkReading(database: database)),
      podcastReading: RoutingPodcastReading(
        abs: DefaultPodcastReading(database: database),
        rss: rssPodcastReading),
      podcastRefreshing: RoutingPodcastRefreshing(
        abs: podcastShowRefreshSlot,
        rss: NativePodcastSubscriptionsGatedRefreshing(
          child: podcastServices.accountFree.rssPodcastRefreshing,
          reading: nativePodcastSubscriptions)),
      rssFeedRefreshCoordinator: podcastServices.accountFree.rssFeedRefreshCoordinator,
      makePodcastEpisodeIntents: { playback in
        PlaybackPodcastEpisodeIntents(
          playback: playback,
          queue: listeningQueueStoring,
          downloadIntents: handDownloadIntents,
          progress: RoutingPodcastEpisodeProgressBackend(
            abs: ABSEpisodeProgressBackend(progressIntents: itemProgressCoordinator),
            rss: RSSEpisodeProgressBackend(
              episodeStore: rssEpisodeStore,
              stateStore: RSSEpisodeStateStore(database: database),
              // The explicit and bulk finish routes share the ABS intents' cleanup: same
              // preference, same medium-aware action, applied after the durable finish.
              downloadPreferences: downloadPreferences,
              requestFinishedDownloadDeletion: requestFinishedDownloadDeletion,
              placeChanged: { WatchCompanionRuntime.phonePlaceSettled(episodeIds: $0) })),
          savedShelf: savedShelfStoring)
      },
      // Device-owned like the RSS tables; only the runtime graph plays, so only it skips ads.
      skipRanges: {
        #if DEBUG
          // Armed for one launch only: the transcript trigger watches which file is loaded.
          TranscriptDebugTrigger.observing(AdSkipComposition.coordinator)
        #else
          AdSkipComposition.coordinator
        #endif
      }(),
      // Device-owned, so the figure survives logout and an account switch.
      timeSaved: TimeSavedComposition.store,
      // Device-owned analysis like ad skip; the account's own show settings join the RSS ones.
      trim: trimSilencesShowSettings.flatMap {
        PauseTrimComposition.playbackDependencies(engine: hardware.engine, showSettings: $0)
      },
      playbackContinuation: playback.continuation,
      smartListRun: playback.smartListRun,
      listeningQueueReading: listeningQueueReading,
      listeningQueueStoring: listeningQueueStoring,
      savedShelfStoring: savedShelfStoring,
      savedShelfReading: savedShelfReading,
      // The per-title speed store and the app-wide default it resolves against. The default is
      // the same `UserDefaults` key `PlayerController` reads at process start: one shared value,
      // not a second copy that could disagree with the restored rate.
      itemPlaybackSettingsReading: itemPlaybackSettingsAccess,
      itemPlaybackSettingsWriting: itemPlaybackSettingsAccess,
      playbackPreferences: UserDefaultsPlaybackPreferences(),
      // The real `PodcastSettingsStore` built in `init` (shared with `sharedServices`'s own
      // `podcastAutoDownload` construction) rather than the `NoOp` defaults.
      podcastSettingsReading: podcastSettingsAccess,
      podcastSettingsWriting: podcastSettingsAccess,
      nativePodcastSettingsAccess: NativePodcastSettingsStore(database: database),
      // The account-scoped ordering store built in `init`. The setup-only graph never supplies
      // this slot, so it keeps `NoOpPodcastShowOrdering` and opens no observation over
      // account-owned tables before there is an account.
      podcastShowOrdering: podcastShowOrdering,
      carPlayBrowseSources: downloadAutomation.carPlayBrowseSources,
      // The real cross-library FTS5 read, account-scoped recents constructed in `init`, and the
      // live `/authors|series` fetch: the composition's last three no-op-defaulted
      // `AppDependencies` slots.
      searchReading: DefaultSearchReading(database: database),
      recentSearchStore: recentSearchStore,
      authorSeriesReading: authorSeriesSlot,
      libraryCollections: runtime?.libraryCollections ?? .unavailable,
      serverAccountReading: serverAccountReadingSlot,
      librarySelectionReading: librarySelectionStore,
      nativePodcastSubscriptionsReading: nativePodcastSubscriptions,
      accountIdentityReading: DefaultAccountIdentityReading(database: database),
      nativePodcastSubscriptionsWriting: NotificationDisarmingNativePodcastSubscriptions(
        writing: nativePodcastSubscriptionsWriting, notifications: notificationLifecycle),
      nativeEpisodeServerSaving: services?.nativeEpisodeServerSaving
        ?? NoOpNativeEpisodeServerSaving(),
      nativeEpisodeServerSaveBatchSaving: services?.nativeEpisodeServerSaveBatchSaving
        ?? NoOpNativeEpisodeServerSaveBatchSaving(),
      nativeEpisodeServerSaveRecovering: services?.nativeEpisodeServerSaveRecovering
        ?? NoOpNativeEpisodeServerSaveRecovering(),
      nativeEpisodeServerSaveStatusReading: nativeEpisodeServerSaveStatusReading,
      nativeEpisodeIDResolving: nativeEpisodeIDResolving,
      serverPodcastMutationCapabilityReading: services?.serverPodcastMutationCapabilityReading
        ?? NoOpServerPodcastMutationCapabilityReading(),
      serverPodcastAutomationSettingsWriting: services?.serverPodcastAutomationSettingsWriting
        ?? NoOpServerPodcastAutomationSettingsWriting(),
      ebookDelivery: itemDetailServices.ebookDelivery,
      notificationIntentReading: notificationIntent,
      notificationIntentWriting: notificationIntent,
      localNotificationAuthorizer: PodcastLocalNotificationCenter.shared,
      rssNotificationLifecycle: notificationLifecycle,
      nativePodcastShowsReading: rssPodcastReading,
      // One read for both sources, so a grid that mixes them gets one consistent emission.
      podcastShowActivityReading: CombinedPodcastShowActivityReading(
        database: database, accountId: audiobookshelf?.account?.id),
      rssEpisodeArtworkReading: DefaultRSSEpisodeArtworkReading(database: database),
      rssSearchReading: DefaultRSSSearchReading(database: database),
      nativeFeedRecoveryReading: rssFeedStore,
      librarySelectionWriting: librarySelectionStore,
      librarySelectionDiscovery: librarySelectionDiscovery,
      nativeFeedFollowing: RSSFeedFollowing(
        store: rssFeedStore, credentialStore: feedCredentialStore),
      nativeFeedManaging: RSSFeedManaging(
        store: rssFeedStore, credentialStore: feedCredentialStore,
        credentialUpdateHandler: downloadCoordinator,
        refreshing: podcastServices.accountFree.rssPodcastRefreshing,
        notificationLifecycle: notificationLifecycle,
        downloadFileCleaner: downloadCoordinator),
      nativeSubscriptionOPMLExporter: RSSSubscriptionOPMLExporter(
        store: RSSFeedStore(database: database)),
      nativePodcastShowOrdering: RSSShowOrdering(store: RSSFeedStore(database: database)),
      downloadActivityReading: DefaultDownloadActivityReading(database: database),
      // Account-scoped trace and the device's Health read; only the runtime graph plays.
      sleepRewind: sleepRewind
    )
  }
}
