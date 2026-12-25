import ABSApi
import AppModel
import Foundation
import Persistence
import SyncEngine

extension AppEnvironment {
  /// The account-bound inputs and services the runtime path composes when it has a server.
  ///
  /// Podcasts-only passes `nil` everywhere this is accepted, and each factory supplies a named
  /// no-op for the Audiobookshelf-only slot it would otherwise fill. `runtime` is set by
  /// `makeAudiobookshelfRuntime` once the shared graph (playback, downloads, the queue) exists;
  /// the earlier factories read only `account`, `client` and `services`.
  struct AudiobookshelfContext {
    let account: AccountRecord?
    let client: ABSClient
    let services: PodcastBackgroundRefreshHardware.AudiobookshelfServices
    let runtime: AudiobookshelfRuntime?

    func withRuntime(_ runtime: AudiobookshelfRuntime) -> Self {
      Self(account: account, client: client, services: services, runtime: runtime)
    }
  }

  /// The pieces that exist only with a server: the sync engine, the resolution centre, the runtime
  /// account lifecycle and its removal coordinator, endpoint switching, catalogue refresh, the
  /// server account reading, Collections, and the two account-bound tasks.
  struct AudiobookshelfRuntime {
    let syncEngine: SyncEngine
    let resolutionCenter: ResolutionCenter
    let accountLifecycle: AccountLifecycleService
    let endpointSwitchCoordinator: EndpointSwitchCoordinator
    let serverAddressesModel: ServerAddressesModel
    let nativeEpisodeServerSaveRecoveryTask: Task<Void, Never>
    let outboxReachabilityDrainTask: Task<Void, Never>
    let libraryCollections: LibraryCollectionsAccess
    let authorSeriesService: AuthorSeriesService
    let podcastShowRefresh: PodcastRefreshCoordinator
    let serverAccountReading: ServerAccountReadingService
  }

  /// Composes the Audiobookshelf-only steps from the shared graph. Only called when
  /// `audiobookshelf` is non-nil, so the podcasts-only graph never reaches a client or a
  /// reachability monitor.
  @MainActor
  static func makeAudiobookshelfRuntime(
    audiobookshelf: AudiobookshelfContext,
    database: AppDatabase,
    accountDAO: AccountDAO,
    hardware: PlaybackHardware,
    lifecycle: ScenePhaseAppLifecycle,
    diagnostics: DiagnosticsStore,
    diagnosticsRootURL: URL,
    playback: PlaybackComposition,
    outboxStore: OutboxStore,
    libraryCache: LibraryCacheComposition,
    downloadStore: DownloadStore,
    downloadFileStore: DownloadFileStore,
    downloadCoordinator: DownloadCoordinator,
    accountRemover: AccountRemover,
    tokenStore: KeychainTokenStore,
    customHeaderStore: KeychainCustomHeaderStore,
    serverConfigFactory: ABSServerConfigFactory,
    applicationSupportDirectory: URL?,
    clearCachedArtwork: @escaping @Sendable () async -> Void,
    pinnedListStore: PinnedListStore,
    pinnedListReconciler: PinnedListDownloadReconciler?,
    listeningQueueStoring: any ListeningQueueStoring
  ) -> AudiobookshelfRuntime {
    let client = audiobookshelf.client
    let services = audiobookshelf.services
    let catalogueRefresh = Self.makeCatalogueRefreshComposition(
      database: database, client: client, showRefresh: services.showRefresh)
    let libraryCollectionService = catalogueRefresh.libraryCollectionService

    // The removal sequence shuts the engine down before the purge, so the engine predates the
    // coordinator that holds it.
    let syncEngine = SyncEngine.make(
      client: client,
      database: database,
      diagnostics: diagnostics,
      appLifecycle: lifecycle,
      playback: playback.playbackSyncing,
      localSessionUploadDrain: playback.requestLocalSessionUploadDrain,
      recentEpisodes: catalogueRefresh.recentEpisodes,
      podcastProgressHydration: catalogueRefresh.podcastProgressHydration,
      metadataBackfill: libraryCache.metadataBackfill,
      podcastAutoDownload: services.podcastAutoDownload,
      podcastAutoDownloadReaper: services.podcastAutoDownloadReaper,
      authorSeriesFilterDataRefresh: {
        await catalogueRefresh.authorSeriesService.refreshAllSnapshots()
      },
      libraryCollectionRefresh: {
        await libraryCollectionService.refreshAll(force: true)
        await pinnedListReconciler?.run()
      })

    let resolutionCenter = ResolutionCenter(
      database: database,
      outboxStore: outboxStore,
      downloadStore: downloadStore,
      downloadCoordinator: downloadCoordinator,
      client: client,
      diagnostics: diagnostics,
      // Routes the resolution surface's explicit "Reconnect" action to the same
      // account-lifetime `AuthRecoveryEventBridge`/`AuthRecoveryModel` a latched definitive
      // rejection itself raises, so there is one recovery state whichever path requested it.
      requestReauthentication: {
        await services.authRecoveryEventBridge.requestReauthentication()
      })
    // The bridge must exist before `client` (its auth-event observer) is constructed, so
    // `resolutionCenter`, which needs that `client`, is threaded back in here.
    services.authRecoveryEventBridge.resolutionCenter = resolutionCenter
    services.authRecoveryEventBridge.requestDrainAfterRecovery = playback.requestDrain
    let outboxReachabilityDrainTask = OutboxReachabilityDrainTrigger.start(
      changes: services.serverReachabilityMonitor.changes,
      drainOutbox: playback.requestDrain,
      drainLocalSessionUploads: playback.requestLocalSessionUploadDrain)

    let removalCoordinator = Self.makeRuntimeRemovalCoordinator(
      database: database,
      accountDAO: accountDAO,
      tokenStore: tokenStore,
      customHeaderStore: customHeaderStore,
      accountRemover: accountRemover,
      client: client,
      playbackSyncing: playback.playbackSyncing,
      downloadCoordinator: downloadCoordinator,
      syncEngine: syncEngine,
      requestDrain: playback.requestDrain,
      downloadsRootURL: downloadFileStore.rootURL,
      diagnosticsRootURL: diagnosticsRootURL,
      widgetRootURLs: WidgetFileStore.production(
        applicationSupportDirectory: applicationSupportDirectory
      ).removalRootURLs,
      clearCachedArtwork: clearCachedArtwork)

    let accountLifecycle = Self.makeRuntimeAccountLifecycle(
      database: database,
      accountDAO: accountDAO,
      tokenStore: tokenStore,
      customHeaderStore: customHeaderStore,
      accountRemover: accountRemover,
      client: client,
      removalCoordinator: removalCoordinator,
      clearCachedArtwork: clearCachedArtwork)
    // The bridge/model is cached per server+account key and may have been created from
    // `setupAccountLifecycle` by a cold-launch composition. Rebind it on every runtime
    // AppEnvironment build so recovery always targets this environment's live client, including
    // rebuilds that reuse the existing cached bridge/model.
    services.authRecoveryEventBridge.model.bindAccountLifecycle(accountLifecycle)

    let endpoint = Self.makeEndpointComposition(
      database: database,
      accountDAO: accountDAO,
      tokenStore: tokenStore,
      customHeaderStore: customHeaderStore,
      serverConfigFactory: serverConfigFactory,
      client: client,
      recoveryModel: services.authRecoveryEventBridge.model,
      hardware: hardware,
      downloadCoordinator: downloadCoordinator)

    let libraryCollections = Self.makeLibraryCollectionsComposition(
      database: database,
      account: audiobookshelf.account,
      libraryCollectionService: catalogueRefresh.libraryCollectionService,
      queue: listeningQueueStoring,
      pinnedListStore: pinnedListStore,
      pinnedListReconciler: pinnedListReconciler,
      downloadCoordinator: downloadCoordinator)

    let serverAccountReading = ServerAccountReadingService(
      client: client, database: database, customHeaderStore: customHeaderStore)

    // The pass observes and checkpoints under the account fence; the only request it can send is
    // the enqueue that resumes a `createUncertain` attempt whose show has been re-resolved.
    let nativeEpisodeServerSaveRecoveryTask: Task<Void, Never> = Task {
      _ = await services.nativeEpisodeServerSaveRecovering.recoverPendingAttempts(feedId: nil)
    }

    return AudiobookshelfRuntime(
      syncEngine: syncEngine,
      resolutionCenter: resolutionCenter,
      accountLifecycle: accountLifecycle,
      endpointSwitchCoordinator: endpoint.endpointSwitchCoordinator,
      serverAddressesModel: endpoint.serverAddressesModel,
      nativeEpisodeServerSaveRecoveryTask: nativeEpisodeServerSaveRecoveryTask,
      outboxReachabilityDrainTask: outboxReachabilityDrainTask,
      libraryCollections: libraryCollections,
      authorSeriesService: catalogueRefresh.authorSeriesService,
      podcastShowRefresh: catalogueRefresh.podcastShowRefresh,
      serverAccountReading: serverAccountReading)
  }
}
