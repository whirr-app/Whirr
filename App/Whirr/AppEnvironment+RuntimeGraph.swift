import ABSApi
import AppModel
import Foundation
import Persistence
import PodcastFeeds
import ReaderCore
import SyncEngine

extension AppEnvironment {
  /// Every stored value the runtime path produces, so `init` can unpack one value instead of
  /// assigning twenty stored properties in its own body. `.runtime` and `.podcastsOnly` share the
  /// shape; the Audiobookshelf-only members are nil in the mode.
  struct RuntimeGraph {
    let dependencies: AppDependencies
    let coverImageClient: CoverImageClient
    let authRecoveryModel: AuthRecoveryModel?
    let connectivityModel: ConnectivityModel?
    let endpointSwitchCoordinator: EndpointSwitchCoordinator?
    let downloadCoordinator: DownloadCoordinator?
    let serverAddressesModel: ServerAddressesModel?
    let readerStateReading: any ReaderStateReading
    let supplementReading: any ItemSupplementReading
    let readerTableOfContents: any EPUBTableOfContentsReading
    let readerContentsAccess: any EbookTableOfContentsAccess
    let readerText: any EPUBTextReading
    let readerProgress: any ReaderProgressAccessing
    let readerPreferencesStore: any ReaderPreferencesStoring
    let requestLocalSessionUploadDrain: @concurrent @Sendable () async -> Void
    let smartListServices: SmartListServices?
    let followedShowArtworkWarmPass: FollowedShowArtworkWarmPass?
    let coverPaletteBackfill: CoverPaletteBackfill?
    let libraryCacheLifecycleTask: Task<Void, Never>?
    let downloadAutomationTasks: [Task<Void, Never>]
    let nativeEpisodeServerSaveRecoveryTask: Task<Void, Never>?
    let outboxReachabilityDrainTask: Task<Void, Never>?
    let queueAutoDownloadReconciler: QueueAutoDownloadReconciler?
    let storageCeilingCoordinator: StorageCeilingCoordinator?
    let storageCeilingSummaryReading: any StorageCeilingSummaryReading
    let trimSilencesShowSettings: RoutingTrimSilencesShowSettingsAccess?
    let voiceBoostShowSettings: RoutingVoiceBoostShowSettingsAccess?
    let syncEngine: SyncEngine?

    /// The setup and removal-only graphs: no runtime, so every runtime-only service is inert.
    /// Only the dependencies and the cover client differ between them.
    static func inert(dependencies: AppDependencies, coverImageClient: CoverImageClient) -> Self {
      Self(
        dependencies: dependencies,
        coverImageClient: coverImageClient,
        authRecoveryModel: nil,
        connectivityModel: nil,
        endpointSwitchCoordinator: nil,
        downloadCoordinator: nil,
        serverAddressesModel: nil,
        readerStateReading: NoOpReaderStateReading(),
        supplementReading: NoOpItemSupplementReading(),
        readerTableOfContents: NoOpEPUBTableOfContentsReading(),
        readerContentsAccess: NoOpEbookTableOfContentsAccess(),
        readerText: NoOpEPUBTextReading(),
        readerProgress: NoOpReaderProgressAccess(),
        readerPreferencesStore: NoOpReaderPreferencesStore(),
        requestLocalSessionUploadDrain: {},
        smartListServices: nil,
        followedShowArtworkWarmPass: nil,
        coverPaletteBackfill: nil,
        libraryCacheLifecycleTask: nil,
        downloadAutomationTasks: [],
        nativeEpisodeServerSaveRecoveryTask: nil,
        outboxReachabilityDrainTask: nil,
        queueAutoDownloadReconciler: nil,
        storageCeilingCoordinator: nil,
        storageCeilingSummaryReading: NoOpStorageCeilingSummaryStore(),
        trimSilencesShowSettings: nil,
        voiceBoostShowSettings: nil,
        syncEngine: nil)
    }
  }

  /// The head of the runtime graph: the device-owned services, the shared-services bundle, and the
  /// Audiobookshelf context that bundle did or did not compose.
  struct RuntimeBase {
    let deviceServices: DeviceServicesComposition
    let sharedServices: SharedServicesComposition
    let audiobookshelf: AudiobookshelfContext?
  }

  /// The services every runtime factory below the shared bundle takes: downloads, playback, the
  /// reader, download intents and automation, item detail, and storage.
  struct RuntimeServices {
    let libraryCache: LibraryCacheComposition
    let playback: PlaybackComposition
    let readerBoundaries: ReaderBoundariesComposition
    let downloadIntents: DownloadIntentsComposition
    let itemDetailServices: ItemDetailServicesComposition
    let storage: StorageComposition
    let downloadAutomation: DownloadAutomationComposition
  }

  /// Whom the runtime graph serves. Podcasts-only never has an account; the connected app's account
  /// (or its id) is nil only in a composed test graph with no account row, which gets the
  /// account-scoped no-ops.
  enum RuntimeOwner {
    case audiobookshelf(AccountRecord?)
    case podcastsOnly

    var account: AccountRecord? {
      if case .audiobookshelf(let account) = self { account } else { nil }
    }

    var isPodcastsOnly: Bool {
      if case .podcastsOnly = self { true } else { false }
    }
  }

  struct RuntimeLibraryContext {
    let reading: DefaultLibraryReading
    let selectionStore: LibrarySelectionStore
    let selectionDiscovery: any LibrarySelectionDiscovering
  }

  /// The runtime path with the Audiobookshelf context present or absent. The mode is
  /// this same graph with `audiobookshelf == nil`: every factory builds what it can without a
  /// server, and the Audiobookshelf-only slots get named no-ops.
  @MainActor
  static func makeRuntimeGraph(
    playbackOwner: RuntimePlayback,
    hardware: PlaybackHardware,
    database: AppDatabase,
    accountDAO: AccountDAO,
    lifecycle: ScenePhaseAppLifecycle,
    diagnostics: DiagnosticsStore,
    diagnosticsRootURL: URL,
    owner: RuntimeOwner,
    artwork: ArtworkComposition,
    fallbackAccountLifecycle: AccountLifecycleService,
    podcastsOnlyModeEnabled: Bool,
    removalIsPending: Bool,
    tokenStore: KeychainTokenStore,
    customHeaderStore: KeychainCustomHeaderStore,
    feedCredentialStore: KeychainFeedCredentialStore,
    accountRemover: AccountRemover,
    serverConfigFactory: ABSServerConfigFactory,
    applicationSupportDirectory: URL?,
    defaults: UserDefaults
  ) -> RuntimeGraph {
    let base = Self.makeRuntimeBase(
      playbackOwner: playbackOwner,
      database: database,
      owner: owner,
      artwork: artwork,
      fallbackAccountLifecycle: fallbackAccountLifecycle,
      tokenStore: tokenStore,
      customHeaderStore: customHeaderStore,
      feedCredentialStore: feedCredentialStore,
      diagnostics: diagnostics,
      lifecycle: lifecycle,
      applicationSupportDirectory: applicationSupportDirectory,
      defaults: defaults)
    let deviceServices = base.deviceServices
    let sharedServices = base.sharedServices
    let podcastServices = sharedServices.podcastServices
    let accountFree = podcastServices.accountFree
    let services = Self.makeRuntimeServices(
      playbackOwner: playbackOwner,
      base: base,
      artwork: artwork,
      hardware: hardware,
      database: database,
      accountDAO: accountDAO,
      lifecycle: lifecycle,
      diagnostics: diagnostics,
      feedCredentialStore: feedCredentialStore)
    let library = Self.makeRuntimeLibraryContext(
      database: database,
      owner: owner,
      artwork: artwork,
      serverConfigFactory: serverConfigFactory,
      tokenStore: tokenStore,
      customHeaderStore: customHeaderStore)

    // An account row or the podcasts-only mode keeps the system wake requested (ADR 0001). A
    // connected test graph with no account row schedules nothing, as before.
    let resolvedAccount = try? accountDAO.fetch()
    if resolvedAccount != nil || owner.isPodcastsOnly {
      PodcastBackgroundRefreshHardware.scheduleIfRefreshIsEligible(
        database: database, podcastsOnlyModeEnabled: podcastsOnlyModeEnabled)
    }

    hardware.rebindNowPlaying(
      itemInfoProvider: RoutingNowPlayingItemInfoProvider(
        abs: LibraryBackedNowPlayingItemInfoProvider(database: database, accountDAO: accountDAO),
        rss: RSSBackedNowPlayingItemInfoProvider(database: database)),
      coverImageClient: artwork.artworkClient)

    let audiobookshelfWithRuntime = base.audiobookshelf.map {
      $0.withRuntime(
        Self.makeAudiobookshelfRuntime(
          audiobookshelf: $0,
          database: database,
          accountDAO: accountDAO,
          hardware: hardware,
          lifecycle: lifecycle,
          diagnostics: diagnostics,
          diagnosticsRootURL: diagnosticsRootURL,
          playback: services.playback,
          outboxStore: services.playback.outboxStore,
          libraryCache: services.libraryCache,
          downloadStore: accountFree.downloadStore,
          downloadFileStore: accountFree.downloadFileStore,
          downloadCoordinator: accountFree.downloadCoordinator,
          accountRemover: accountRemover,
          tokenStore: tokenStore,
          customHeaderStore: customHeaderStore,
          serverConfigFactory: serverConfigFactory,
          applicationSupportDirectory: applicationSupportDirectory,
          clearCachedArtwork: artwork.clearCachedArtwork,
          pinnedListStore: services.downloadIntents.pinnedListStore,
          pinnedListReconciler: services.downloadIntents.pinnedListReconciler,
          listeningQueueStoring: services.downloadAutomation.listeningQueueStoring))
    }

    let dependencies = Self.makeRuntimeDependencies(
      database: database,
      accountDAO: accountDAO,
      hardware: hardware,
      lifecycle: lifecycle,
      diagnosticsStore: diagnostics,
      networkConditions: deviceServices.networkConditions,
      accountLifecycle: audiobookshelfWithRuntime?.runtime?.accountLifecycle
        ?? fallbackAccountLifecycle,
      audiobookshelf: audiobookshelfWithRuntime,
      libraryReading: library.reading,
      removalIsPending: removalIsPending,
      podcastsOnlyModeEnabled: podcastsOnlyModeEnabled,
      podcastServices: podcastServices,
      playback: services.playback,
      libraryCache: services.libraryCache,
      downloadAutomation: services.downloadAutomation,
      storageReading: services.storage.storageReading,
      downloadFileStore: accountFree.downloadFileStore,
      downloadCoordinator: accountFree.downloadCoordinator,
      handDownloadIntents: services.downloadIntents.handDownloadIntents,
      downloadPreferences: accountFree.downloadPreferences,
      itemDetailServices: services.itemDetailServices,
      rssPodcastReading: sharedServices.rssPodcastReading,
      nativePodcastSubscriptions: deviceServices.nativePodcastSubscriptions,
      nativePodcastSubscriptionsWriting: deviceServices.nativePodcastSubscriptionsWriting,
      notificationIntent: deviceServices.notificationIntent,
      notificationLifecycle: deviceServices.notificationLifecycle,
      itemPlaybackSettingsAccess: deviceServices.itemPlaybackSettingsAccess,
      podcastSettingsAccess: deviceServices.podcastSettingsAccess,
      trimSilencesShowSettings: services.readerBoundaries.trimSilencesShowSettings,
      nativeEpisodeServerSaveStatusReading: sharedServices.nativeEpisodeServerSaveStatusReading,
      nativeEpisodeIDResolving: sharedServices.nativeEpisodeIDResolving,
      librarySelectionStore: library.selectionStore,
      librarySelectionDiscovery: library.selectionDiscovery,
      feedCredentialStore: feedCredentialStore,
      sleepRewind: SleepRewindComposition.dependencies(
        database: database, accountId: owner.account?.id))

    let nativeEpisodeServerSaveRecoveryTask =
      audiobookshelfWithRuntime?.runtime?.nativeEpisodeServerSaveRecoveryTask
    return RuntimeGraph(
      dependencies: dependencies,
      coverImageClient: artwork.coverImageClient,
      authRecoveryModel: audiobookshelfWithRuntime?.services.authRecoveryEventBridge.model,
      connectivityModel: audiobookshelfWithRuntime?.services.connectivityModel,
      endpointSwitchCoordinator: audiobookshelfWithRuntime?.runtime?.endpointSwitchCoordinator,
      downloadCoordinator: accountFree.downloadCoordinator,
      serverAddressesModel: audiobookshelfWithRuntime?.runtime?.serverAddressesModel,
      readerStateReading: services.readerBoundaries.readerStateReading,
      supplementReading: services.readerBoundaries.supplementReading,
      readerTableOfContents: services.readerBoundaries.readerTableOfContents,
      readerContentsAccess: services.readerBoundaries.readerContentsAccess,
      readerText: services.readerBoundaries.readerText,
      readerProgress: services.readerBoundaries.readerProgress,
      readerPreferencesStore: services.readerBoundaries.readerPreferencesStore,
      requestLocalSessionUploadDrain: services.playback.requestLocalSessionUploadDrain,
      smartListServices: sharedServices.smartListServices,
      followedShowArtworkWarmPass: services.libraryCache.followedShowArtworkWarmPass,
      coverPaletteBackfill: services.libraryCache.coverPaletteBackfill,
      libraryCacheLifecycleTask: services.libraryCache.lifecycleTask,
      downloadAutomationTasks: services.downloadAutomation.downloadAutomationTasks,
      nativeEpisodeServerSaveRecoveryTask: nativeEpisodeServerSaveRecoveryTask,
      outboxReachabilityDrainTask: audiobookshelfWithRuntime?.runtime?.outboxReachabilityDrainTask,
      queueAutoDownloadReconciler: services.downloadAutomation.queueAutoDownloadReconciler,
      storageCeilingCoordinator: services.storage.storageCeilingCoordinator,
      storageCeilingSummaryReading: services.storage.storageCeilingSummaryReading,
      trimSilencesShowSettings: services.readerBoundaries.trimSilencesShowSettings,
      voiceBoostShowSettings: services.readerBoundaries.voiceBoostShowSettings,
      syncEngine: audiobookshelfWithRuntime?.runtime?.syncEngine)
  }

  @MainActor
  private static func makeRuntimeBase(
    playbackOwner: RuntimePlayback,
    database: AppDatabase,
    owner: RuntimeOwner,
    artwork: ArtworkComposition,
    fallbackAccountLifecycle: AccountLifecycleService,
    tokenStore: KeychainTokenStore,
    customHeaderStore: KeychainCustomHeaderStore,
    feedCredentialStore: KeychainFeedCredentialStore,
    diagnostics: DiagnosticsStore,
    lifecycle: ScenePhaseAppLifecycle,
    applicationSupportDirectory: URL?,
    defaults: UserDefaults
  ) -> RuntimeBase {
    let deviceServices = Self.makeDeviceServicesComposition(
      database: database, owner: owner, defaults: defaults, networkConditions: playbackOwner.networkConditions)
    let key: String
    let audiobookshelfInputs: PodcastBackgroundRefreshHardware.AudiobookshelfInputs?
    switch owner {
    case .podcastsOnly:
      key = PodcastBackgroundRefreshHardware.podcastsOnlyKey
      audiobookshelfInputs = nil
    case .audiobookshelf(let account):
      key = Self.sharedServicesKey(server: artwork.serverConfig, accountID: account?.id)
      audiobookshelfInputs = PodcastBackgroundRefreshHardware.AudiobookshelfInputs(
        server: artwork.serverConfig,
        tokenAccount: try? account?.credentialTokenAccount,
        tokenStore: tokenStore,
        customHeaderStore: customHeaderStore,
        accountId: account?.id,
        clearCachedArtwork: artwork.clearCachedArtwork)
    }
    let sharedServices = Self.makeSharedServicesComposition(
      key: key,
      audiobookshelf: audiobookshelfInputs,
      feedCredentialStore: feedCredentialStore,
      database: database,
      diagnostics: diagnostics,
      accountLifecycle: fallbackAccountLifecycle,
      appLifecycle: lifecycle,
      networkConditions: deviceServices.networkConditions,
      podcastSettingsReading: deviceServices.podcastSettingsAccess,
      nativePodcastSubscriptions: deviceServices.nativePodcastSubscriptions,
      notificationIntent: deviceServices.notificationIntent,
      notificationScheduler: PodcastLocalNotificationCenter.shared,
      applicationSupportDirectory: applicationSupportDirectory)
    let audiobookshelf = sharedServices.audiobookshelf.map {
      AudiobookshelfContext(account: owner.account, client: $0.client, services: $0, runtime: nil)
    }
    return RuntimeBase(
      deviceServices: deviceServices, sharedServices: sharedServices,
      audiobookshelf: audiobookshelf)
  }

  @MainActor
  private static func makeRuntimeServices(
    playbackOwner: RuntimePlayback,
    base: RuntimeBase,
    artwork: ArtworkComposition,
    hardware: PlaybackHardware,
    database: AppDatabase,
    accountDAO: AccountDAO,
    lifecycle: ScenePhaseAppLifecycle,
    diagnostics: DiagnosticsStore,
    feedCredentialStore: KeychainFeedCredentialStore
  ) -> RuntimeServices {
    let deviceServices = base.deviceServices
    let sharedServices = base.sharedServices
    let accountFree = sharedServices.podcastServices.accountFree
    let networkConditions = deviceServices.networkConditions
    let libraryCache = Self.makeLibraryCacheComposition(
      database: database,
      paletteService: artwork.paletteService,
      coverImageClient: artwork.coverImageClient,
      rssArtworkClient: artwork.rssArtworkClient,
      artworkClient: artwork.artworkClient,
      preparedArtworkScope: artwork.preparedArtworkScope,
      rssPodcastReading: sharedServices.rssPodcastReading,
      nativePodcastSubscriptions: deviceServices.nativePodcastSubscriptions,
      audiobookshelf: base.audiobookshelf,
      networkConditions: networkConditions,
      lifecycle: lifecycle)
    let playback = Self.makePlaybackComposition(
      playbackOwner: playbackOwner,
      hardware: hardware,
      database: database,
      smartListServices: sharedServices.smartListServices,
      accountDAO: accountDAO,
      audiobookshelf: base.audiobookshelf,
      accountFree: accountFree,
      diagnostics: diagnostics,
      networkConditions: networkConditions,
      downloadStore: accountFree.downloadStore,
      downloadFileStore: accountFree.downloadFileStore,
      downloadCoordinator: accountFree.downloadCoordinator,
      downloadPreferences: accountFree.downloadPreferences,
      rssFileStore: accountFree.rssFileStore,
      feedCredentialStore: feedCredentialStore,
      nativeSubscriptionsEnabledNow: deviceServices.nativeSubscriptionsEnabledNow,
      isSignedIn: base.audiobookshelf?.account?.id != nil)
    let readerBoundaries = Self.makeReaderBoundariesComposition(
      database: database,
      downloadRootURL: accountFree.downloadFileStore.rootURL,
      audiobookshelf: base.audiobookshelf,
      itemProgress: playback.itemProgressCoordinator)
    let downloadIntents = Self.makeDownloadIntentsComposition(
      playbackOwner: playbackOwner,
      database: database,
      audiobookshelf: base.audiobookshelf,
      downloadCoordinator: accountFree.downloadCoordinator,
      downloadStore: accountFree.downloadStore,
      diagnostics: diagnostics,
      smartListDownloadStore: accountFree.smartListDownloadStore)
    let storage = Self.makeStorageComposition(
      database: database,
      audiobookshelf: base.audiobookshelf,
      accountFree: accountFree,
      downloadCoordinator: accountFree.downloadCoordinator,
      downloadPreferences: accountFree.downloadPreferences)
    let downloadAutomation = Self.makeDownloadAutomationComposition(
      database: database,
      audiobookshelf: base.audiobookshelf,
      lifecycle: lifecycle,
      networkConditions: networkConditions,
      diagnostics: diagnostics,
      downloadCoordinator: accountFree.downloadCoordinator,
      downloadPreferences: accountFree.downloadPreferences,
      storageReading: storage.storageReading,
      storageCeilingCoordinator: storage.storageCeilingCoordinator,
      pinnedListReconciler: downloadIntents.pinnedListReconciler,
      smartListDownloads: (
        accountFree.smartListDownloadReconciler, accountFree.smartListDownloadStore
      ))
    return RuntimeServices(
      libraryCache: libraryCache,
      playback: playback,
      readerBoundaries: readerBoundaries,
      downloadIntents: downloadIntents,
      itemDetailServices: Self.makeItemDetailServicesComposition(
        database: database, audiobookshelf: base.audiobookshelf),
      storage: storage,
      downloadAutomation: downloadAutomation)
  }

  @MainActor
  private static func makeRuntimeLibraryContext(
    database: AppDatabase,
    owner: RuntimeOwner,
    artwork: ArtworkComposition,
    serverConfigFactory: ABSServerConfigFactory,
    tokenStore: KeychainTokenStore,
    customHeaderStore: KeychainCustomHeaderStore
  ) -> RuntimeLibraryContext {
    // Podcasts-only connects a server from Settings, so it discovers libraries for that sign-in;
    // the connected graph's libraries were chosen before it was built.
    let selectionDiscovery: any LibrarySelectionDiscovering =
      owner.isPodcastsOnly
      ? Self.makeLibrarySelectionDiscovery(
        database: database,
        serverConfigFactory: serverConfigFactory,
        tokenStore: tokenStore,
        customHeaderStore: customHeaderStore,
        clearCachedArtwork: artwork.clearCachedArtwork)
      : NoOpLibrarySelectionDiscovery()
    return RuntimeLibraryContext(
      reading: DefaultLibraryReading(database: database),
      selectionStore: LibrarySelectionStore(database: database),
      selectionDiscovery: selectionDiscovery)
  }
}
