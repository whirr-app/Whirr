import ABSApi
import AppModel
import Foundation
import Persistence
import SyncEngine

extension PodcastBackgroundRefreshHardware {
  /// The inputs only a connected graph has. Passing them composes the Audiobookshelf half; passing
  /// `nil` composes the account-free bundle alone, which is what a launch with no server needs.
  struct AudiobookshelfInputs: Sendable {
    let server: ABSServerConfig
    let tokenAccount: TokenAccount?
    let tokenStore: KeychainTokenStore
    let customHeaderStore: any CustomHeaderStoring
    /// `nil` for a connected graph whose account row has not resolved yet (tests compose `.runtime`
    /// without one); the server-save and automatic-download seams then stay inert.
    let accountId: Int64?
    let clearCachedArtwork: @Sendable () async -> Void
  }

  /// The Audiobookshelf half: the client and everything bound to a server and account.
  struct AudiobookshelfServices: Sendable {
    let client: ABSClient
    /// The account-lifetime auth-recovery bridge/model, cached under the same key as the client so
    /// an `AppEnvironment` rebuild or same-process background wake reuses the same instance.
    let authRecoveryEventBridge: AuthRecoveryEventBridge
    /// The account-lifetime reachability monitor and its AppModel projection, cached under the
    /// same server+account key as the client so foreground and background composition never
    /// publish from competing monitors.
    let serverReachabilityMonitor: ServerReachabilityMonitor
    let serverReachabilityObserver: ServerReachabilityMonitorAdapter
    let connectivityModel: ConnectivityModel
    let nativeEpisodeServerSaving: any NativeEpisodeServerSaving
    let nativeEpisodeServerSaveBatchSaving: any NativeEpisodeServerSaveBatchSaving
    let nativeEpisodeServerSaveRecovering: any NativeEpisodeServerSaveRecovering
    let serverPodcastMutationCapabilityReading: any ServerPodcastMutationCapabilityReading
    /// ADR 0017: writes a server show's automatic-download settings and confirms them through
    /// `showRefresh`, the same coordinator the show screen refreshes with.
    let serverPodcastAutomationSettingsWriting: any ServerPodcastAutomationSettingsWriting
    let showRefresh: PodcastRefreshCoordinator
    /// `nil` only when no account id was supplied (the runtime graph always has one). Mirrors the
    /// other "no-op unless an account is known" optionals in this composition.
    let podcastAutoDownload: PodcastAutoDownloadCoordinator?
    let podcastAutoDownloadReaper: PodcastAutoDownloadReaper?
  }

  struct SharedServices: Sendable {
    let accountFree: AccountFreeServices
    let audiobookshelf: AudiobookshelfServices?
  }

  /// The cache key of the bundle a launch with no server composes, so every account-free entry
  /// joins one `DownloadCoordinator`.
  static let podcastsOnlyKey = "podcasts-only"

  /// Keeps the API request gate, download queue and automatic-download coordinators/reapers
  /// process-wide, so a background launch that becomes foreground (or vice versa) joins the same
  /// in-flight work.
  ///
  /// Composed in construction phases, in this order, because later phases take earlier ones as
  /// parameters: connectivity and client, server-save seams, downloads, podcast refresh. The order
  /// is load-bearing (see each phase), so a phase's body must not be reordered. Without
  /// `audiobookshelf` the first two phases are skipped and the download coordinator is built with
  /// no client.
  @MainActor
  static func sharedServices(
    key: String,
    audiobookshelf: AudiobookshelfInputs?,
    feedCredentialStore: any FeedCredentialStoring,
    database: AppDatabase,
    diagnostics: DiagnosticsStore,
    accountLifecycle: any AccountLifecycle,
    appLifecycle: any AppLifecycle,
    networkConditions: any NetworkConditions,
    podcastSettingsReading: any PodcastSettingsReading,
    nativePodcastSubscriptions: any NativePodcastSubscriptionsReading,
    notificationIntent: any RSSNotificationIntentReading,
    notificationScheduler: any RSSLocalNotificationScheduling,
    applicationSupportDirectory: URL? = nil
  ) -> SharedServices {
    guard let audiobookshelf else {
      if let cachedServices, cachedServices.key == key {
        return cachedServices.value
      }
      let value = SharedServices(
        accountFree: makeAccountFreeServices(
          client: nil,
          accountId: nil,
          database: database,
          diagnostics: diagnostics,
          accountLifecycle: accountLifecycle,
          networkConditions: networkConditions,
          feedCredentialStore: feedCredentialStore,
          podcastSettingsReading: podcastSettingsReading,
          nativePodcastSubscriptions: nativePodcastSubscriptions,
          notificationIntent: notificationIntent,
          notificationScheduler: notificationScheduler,
          applicationSupportDirectory: applicationSupportDirectory),
        audiobookshelf: nil)
      cachedServices = (key, value)
      return value
    }
    return connectedSharedServices(
      key: key,
      audiobookshelf: audiobookshelf,
      feedCredentialStore: feedCredentialStore,
      database: database,
      diagnostics: diagnostics,
      accountLifecycle: accountLifecycle,
      appLifecycle: appLifecycle,
      networkConditions: networkConditions,
      podcastSettingsReading: podcastSettingsReading,
      nativePodcastSubscriptions: nativePodcastSubscriptions,
      notificationIntent: notificationIntent,
      notificationScheduler: notificationScheduler,
      applicationSupportDirectory: applicationSupportDirectory
    ).services
  }

  /// The connected bundle and the Audiobookshelf half it was composed with, so a caller that
  /// supplied inputs never re-opens the bundle's optional to reach them.
  @MainActor
  static func connectedSharedServices(
    key: String,
    audiobookshelf: AudiobookshelfInputs,
    feedCredentialStore: any FeedCredentialStoring,
    database: AppDatabase,
    diagnostics: DiagnosticsStore,
    accountLifecycle: any AccountLifecycle,
    appLifecycle: any AppLifecycle,
    networkConditions: any NetworkConditions,
    podcastSettingsReading: any PodcastSettingsReading,
    nativePodcastSubscriptions: any NativePodcastSubscriptionsReading,
    notificationIntent: any RSSNotificationIntentReading,
    notificationScheduler: any RSSLocalNotificationScheduling,
    applicationSupportDirectory: URL? = nil
  ) -> (services: SharedServices, audiobookshelf: AudiobookshelfServices) {
    if let cachedServices, cachedServices.key == key,
      let audiobookshelfPart = cachedServices.value.audiobookshelf
    {
      return (cachedServices.value, audiobookshelfPart)
    }

    let connectivity = makeConnectivity(
      inputs: audiobookshelf,
      database: database,
      accountLifecycle: accountLifecycle,
      appLifecycle: appLifecycle,
      diagnostics: diagnostics)
    let serverSave = makeServerSave(
      inputs: audiobookshelf,
      client: connectivity.client,
      database: database,
      feedCredentialStore: feedCredentialStore,
      nativePodcastSubscriptions: nativePodcastSubscriptions)
    let accountFree = makeAccountFreeServices(
      client: connectivity.client,
      accountId: audiobookshelf.accountId,
      database: database,
      diagnostics: diagnostics,
      accountLifecycle: accountLifecycle,
      networkConditions: networkConditions,
      feedCredentialStore: feedCredentialStore,
      podcastSettingsReading: podcastSettingsReading,
      nativePodcastSubscriptions: nativePodcastSubscriptions,
      notificationIntent: notificationIntent,
      notificationScheduler: notificationScheduler,
      applicationSupportDirectory: applicationSupportDirectory)
    let audiobookshelfPart = makeAudiobookshelfServices(
      inputs: audiobookshelf,
      connectivity: connectivity,
      serverSave: serverSave,
      accountFree: accountFree,
      database: database,
      diagnostics: diagnostics,
      accountLifecycle: accountLifecycle,
      networkConditions: networkConditions,
      podcastSettingsReading: podcastSettingsReading)
    let value = SharedServices(accountFree: accountFree, audiobookshelf: audiobookshelfPart)
    cachedServices = (key, value)
    return (value, audiobookshelfPart)
  }

  /// The reachability monitor, the client bound to it, and the account-lifetime auth-recovery
  /// bridge. Order: the monitor and bridge must predate the client.
  private struct Connectivity {
    let client: ABSClient
    let authRecoveryEventBridge: AuthRecoveryEventBridge
    let monitor: ServerReachabilityMonitor
    let observer: ServerReachabilityMonitorAdapter
    let connectivityModel: ConnectivityModel
  }

  @MainActor
  private static func makeConnectivity(
    inputs: AudiobookshelfInputs,
    database: AppDatabase,
    accountLifecycle: any AccountLifecycle,
    appLifecycle: any AppLifecycle,
    diagnostics: DiagnosticsStore
  ) -> Connectivity {
    // The monitor must predate the client because the client receives the monitor adapter,
    // while the monitor's explicit `/status` probe needs that same client. This late-bound probe
    // keeps the construction order acyclic and returns an unanswered result if a cold-launch
    // trigger arrives before the binding below.
    let serverStatusProbe = LateBoundServerStatusProbe()
    let serverReachabilityMonitor = ServerReachabilityMonitor(
      path: RealPathObserving(),
      probe: serverStatusProbe,
      appLifecycle: appLifecycle,
      clock: SystemSyncClock())
    let serverReachabilityObserver = ServerReachabilityMonitorAdapter(
      monitor: serverReachabilityMonitor)
    // Constructed before the client, which uses it as its auth-event observer (see
    // `AuthRecoveryEventBridge` for the construction-order knot).
    let authRecoveryEventBridge = AuthRecoveryEventBridge(
      accountLifecycle: accountLifecycle,
      diagnostics: diagnostics,
      accountId: inputs.accountId)
    // Bound to the signed-in account: this bundle can outlive it in anything that retains it,
    // and an unbound client would then authenticate as the next account against this server.
    let client = ABSClient.production(
      server: inputs.server,
      account: inputs.tokenAccount,
      tokenStore: inputs.tokenStore,
      customHeaderStore: inputs.customHeaderStore,
      clearCachedArtwork: inputs.clearCachedArtwork,
      serverDateObserving: AccountServerTimeObserver(database: database),
      authEventObserving: authRecoveryEventBridge,
      serverReachabilityObserving: serverReachabilityObserver)
    serverStatusProbe.setClient(client)
    let connectivityModel = ConnectivityModel(monitor: serverReachabilityMonitor)
    return Connectivity(
      client: client,
      authRecoveryEventBridge: authRecoveryEventBridge,
      monitor: serverReachabilityMonitor,
      observer: serverReachabilityObserver,
      connectivityModel: connectivityModel)
  }

  /// The server-save seams, all four pointing at one coordinator. Inert without an account.
  private struct ServerSave {
    let serverPodcastMutationCapabilityReading: any ServerPodcastMutationCapabilityReading
    let nativeEpisodeServerSaving: any NativeEpisodeServerSaving
    let nativeEpisodeServerSaveBatchSaving: any NativeEpisodeServerSaveBatchSaving
    let nativeEpisodeServerSaveRecovering: any NativeEpisodeServerSaveRecovering
  }

  @MainActor
  private static func makeServerSave(
    inputs: AudiobookshelfInputs,
    client: ABSClient,
    database: AppDatabase,
    feedCredentialStore: any FeedCredentialStoring,
    nativePodcastSubscriptions: any NativePodcastSubscriptionsReading
  ) -> ServerSave {
    // This coordinator is account-lifetime state, so it belongs in the same server+account cache
    // as the client and the other podcast coordinators. A runtime composition without an account
    // stays inert even when tests request the runtime mode defensively.
    if inputs.accountId != nil {
      let capabilityReader = ServerPodcastMutationCapabilityService(
        client: client, database: database)
      let coordinator = NativeEpisodeServerSaveCoordinator(
        accountReader: PersistenceNativeEpisodeServerSaveAccountReader(database: database),
        capabilityReader: capabilityReader,
        commandReader: PersistenceNativeEpisodeServerSaveCommandReader(
          database: database,
          feedCredentialStore: feedCredentialStore,
          nativeSubscriptions: nativePodcastSubscriptions),
        destinationResolver: ServerPodcastDestinationResolver(client: client),
        podcastWriter: client,
        itemDetailReader: client,
        attemptStore: NativeEpisodeServerSaveAttemptStore(database: database),
        nativeSubscriptions: nativePodcastSubscriptions)
      return ServerSave(
        serverPodcastMutationCapabilityReading: capabilityReader,
        nativeEpisodeServerSaving: coordinator,
        nativeEpisodeServerSaveBatchSaving: coordinator,
        nativeEpisodeServerSaveRecovering: coordinator)
    }
    return ServerSave(
      serverPodcastMutationCapabilityReading: NoOpServerPodcastMutationCapabilityReading(),
      nativeEpisodeServerSaving: NoOpNativeEpisodeServerSaving(),
      nativeEpisodeServerSaveBatchSaving: NoOpNativeEpisodeServerSaveBatchSaving(),
      nativeEpisodeServerSaveRecovering: NoOpNativeEpisodeServerSaveRecovering())
  }

  /// The Audiobookshelf automatic-download pass and reaper, the show refresh both the show screen
  /// and the background pass use, and the automation writer that confirms a write through it.
  @MainActor
  private static func makeAudiobookshelfServices(
    inputs: AudiobookshelfInputs,
    connectivity: Connectivity,
    serverSave: ServerSave,
    accountFree: AccountFreeServices,
    database: AppDatabase,
    diagnostics: DiagnosticsStore,
    accountLifecycle: any AccountLifecycle,
    networkConditions: any NetworkConditions,
    podcastSettingsReading: any PodcastSettingsReading
  ) -> AudiobookshelfServices {
    let autoDownload = makePodcastAutoDownload(
      accountId: inputs.accountId,
      database: database,
      downloadCoordinator: accountFree.downloadCoordinator,
      accountLifecycle: accountLifecycle,
      networkConditions: networkConditions,
      podcastSettingsReading: podcastSettingsReading,
      diagnostics: diagnostics)
    let show = makeShowRefresh(
      accountId: inputs.accountId,
      database: database,
      client: connectivity.client,
      podcastAutoDownload: autoDownload.podcastAutoDownload,
      podcastAutoDownloadReaper: autoDownload.podcastAutoDownloadReaper,
      serverPodcastMutationCapabilityReading: serverSave.serverPodcastMutationCapabilityReading,
      diagnostics: diagnostics)
    return AudiobookshelfServices(
      client: connectivity.client,
      authRecoveryEventBridge: connectivity.authRecoveryEventBridge,
      serverReachabilityMonitor: connectivity.monitor,
      serverReachabilityObserver: connectivity.observer,
      connectivityModel: connectivity.connectivityModel,
      nativeEpisodeServerSaving: serverSave.nativeEpisodeServerSaving,
      nativeEpisodeServerSaveBatchSaving: serverSave.nativeEpisodeServerSaveBatchSaving,
      nativeEpisodeServerSaveRecovering: serverSave.nativeEpisodeServerSaveRecovering,
      serverPodcastMutationCapabilityReading: serverSave.serverPodcastMutationCapabilityReading,
      serverPodcastAutomationSettingsWriting: show.automationSettingsWriting,
      showRefresh: show.showRefresh,
      podcastAutoDownload: autoDownload.podcastAutoDownload,
      podcastAutoDownloadReaper: autoDownload.podcastAutoDownloadReaper)
  }

  /// The account-owned auto-download coordinator and its reaper. Both require an account, as the
  /// selection store is the server's.
  @MainActor
  private static func makePodcastAutoDownload(
    accountId: Int64?,
    database: AppDatabase,
    downloadCoordinator: DownloadCoordinator,
    accountLifecycle: any AccountLifecycle,
    networkConditions: any NetworkConditions,
    podcastSettingsReading: any PodcastSettingsReading,
    diagnostics: DiagnosticsStore
  ) -> (
    podcastAutoDownload: PodcastAutoDownloadCoordinator?,
    podcastAutoDownloadReaper: PodcastAutoDownloadReaper?
  ) {
    guard let accountId else { return (nil, nil) }
    return (
      PodcastAutoDownloadCoordinator(
        selecting: PodcastAutoDownloadSelectionStore(database: database, accountId: accountId),
        planner: downloadCoordinator,
        accountLifecycle: accountLifecycle,
        networkConditions: networkConditions,
        podcastSettingsReading: podcastSettingsReading,
        lowDiskGating: downloadCoordinator,
        diagnostics: diagnostics,
        accountId: accountId),
      PodcastAutoDownloadReaper(
        reapCandidateProvider: PodcastAutoDownloadReapStore(database: database, accountId: accountId),
        purging: downloadCoordinator,
        diagnostics: diagnostics,
        accountId: accountId)
    )
  }

  /// The show refresh both the show screen and the background pass use, and the automation writer
  /// that confirms a write through it.
  @MainActor
  private static func makeShowRefresh(
    accountId: Int64?,
    database: AppDatabase,
    client: ABSClient,
    podcastAutoDownload: PodcastAutoDownloadCoordinator?,
    podcastAutoDownloadReaper: PodcastAutoDownloadReaper?,
    serverPodcastMutationCapabilityReading: any ServerPodcastMutationCapabilityReading,
    diagnostics: DiagnosticsStore
  ) -> (showRefresh: PodcastRefreshCoordinator, automationSettingsWriting: any ServerPodcastAutomationSettingsWriting) {
    let showRefresh = PodcastRefreshCoordinator(
      database: database,
      client: client,
      persistence: PodcastRefreshStore(database: database),
      diagnostics: diagnostics,
      podcastAutoDownload: podcastAutoDownload,
      podcastAutoDownloadReaper: podcastAutoDownloadReaper)
    // ADR 0017: the same capability reader and refresh coordinator the show screen already uses,
    // so a write's confirming refresh also runs the device auto-download and reaper passes. Inert
    // without an account, like every other server-save seam above.
    let automationSettingsWriting: any ServerPodcastAutomationSettingsWriting
    if accountId != nil {
      automationSettingsWriting = ServerPodcastAutomationSettingsService(
        client: client,
        capabilityReader: serverPodcastMutationCapabilityReading,
        accountReader: PersistenceNativeEpisodeServerSaveAccountReader(database: database),
        refreshing: showRefresh)
    } else {
      automationSettingsWriting = NoOpServerPodcastAutomationSettingsWriting()
    }
    return (showRefresh, automationSettingsWriting)
  }
}
