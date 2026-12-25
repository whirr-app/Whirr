import ABSApi
import AppModel
import Foundation
import Persistence
import SyncEngine

extension PodcastBackgroundRefreshHardware {
  /// Everything the bundle composes without an Audiobookshelf server: the two download queues and
  /// their file stores, the RSS feed refresh spine, the device-owned automatic-download pass and
  /// its reaper, and the Smart List download reconciler.
  ///
  /// No member is a server client, and this file never constructs one: the only client it sees is
  /// the connected graph's, handed to `DownloadCoordinator` for Audiobookshelf transfers. Composed
  /// with no Audiobookshelf inputs, the coordinator gets none, which is the podcasts-only guarantee.
  struct AccountFreeServices: Sendable {
    /// The account-lifetime `DownloadCoordinator`, shared by the foreground `AppEnvironment` graph
    /// and the cold-launch-safe background composition. A second instance would race the first
    /// over the two-transfer cap and session subscription (see `DownloadCoordinator.make`).
    let downloadCoordinator: DownloadCoordinator
    /// Exposed alongside `downloadCoordinator` because `AppEnvironment` also builds
    /// `PlaybackSessionCoordinator`/`ResolutionCenter`/`AccountRemovalCoordinator` directly against
    /// the store/file-store/preferences.
    let downloadStore: DownloadStore
    let downloadFileStore: DownloadFileStore
    let rssDownloadStore: RSSDownloadStore
    let rssFileStore: RSSFileStore
    let rssPodcastRefreshing: RSSPodcastRefreshing
    /// The production trigger surface wraps the bounded feed pass with one shared RSS automatic
    /// selection/reap sequence. Foreground and background callers therefore use identical gates.
    let rssFeedRefreshCoordinator: RSSRefreshAutomationCoordinator
    let rssActivePlaybackTracker: RSSActivePlaybackTracker
    let downloadPreferences: any DownloadPreferences
    /// Reaps device-owned (RSS) auto-downloads. Built with the account-free bundle: the RSS stores
    /// ignore the account, and the pass refuses during an account removal through its lifecycle
    /// gate (see `PodcastAutoDownloadAccountRequirement`).
    let rssPodcastAutoDownload: PodcastAutoDownloadCoordinator
    let rssPodcastAutoDownloadReaper: PodcastAutoDownloadReaper
    /// Per-list Smart List auto-download. Shared by the foreground triggers and the background
    /// refresh pass so concurrent callers join one pass.
    let smartListDownloadReconciler: SmartListDownloadReconciler
    let smartListDownloadStore: SmartListDownloadStore
  }

  /// The background composition of the account-free bundle: the same key a podcasts-only foreground
  /// graph uses, so a transfer that finished while suspended reaches the one `DownloadCoordinator`.
  /// Every input matches the foreground's: the Keychain feed credential store, the real
  /// notification intent and scheduler, and `NativePodcastSettingsStore`. The mode holds native
  /// subscriptions on, so this passes the default-on `NoOpNativePodcastSubscriptionsReading` rather
  /// than the stored preference; the foreground composition must pass an equivalent reading.
  ///
  /// `nil` when the Keychain is unavailable (before first unlock), as for the account path.
  @MainActor
  static func podcastsOnlyServices(
    database: AppDatabase,
    networkConditions: any NetworkConditions,
    applicationSupportDirectory: URL? = nil
  ) -> SharedServices? {
    guard
      let feedCredentialStore = try? KeychainFeedCredentialStore(),
      let accountLifecycle = podcastsOnlyAccountLifecycle(database: database)
    else { return nil }
    return sharedServices(
      key: podcastsOnlyKey,
      audiobookshelf: nil,
      feedCredentialStore: feedCredentialStore,
      database: database,
      diagnostics: DiagnosticsStore(database: database),
      accountLifecycle: accountLifecycle,
      appLifecycle: AppEnvironment.sharedLifecycle,
      networkConditions: networkConditions,
      podcastSettingsReading: NativePodcastSettingsStore(database: database),
      nativePodcastSubscriptions: NoOpNativePodcastSubscriptionsReading(),
      notificationIntent: PodcastNotificationPreference(defaults: UserDefaults.standard),
      notificationScheduler: PodcastLocalNotificationCenter.shared,
      applicationSupportDirectory: applicationSupportDirectory)
  }

  /// Mirrors the connected background entry's lifecycle so the RSS automatic-download pass sees
  /// the same answers: it reports no account and no removal, and the entry's own journal check is
  /// what refuses a wake during a removal.
  @MainActor
  private static func podcastsOnlyAccountLifecycle(
    database: AppDatabase
  ) -> AccountLifecycleService? {
    guard let tokenStore = try? KeychainTokenStore(),
      let customHeaderStore = try? KeychainCustomHeaderStore()
    else { return nil }
    return makeAccountLifecycle(
      tokenStore: tokenStore, customHeaderStore: customHeaderStore, database: database)
  }

  /// The account-free phases, in their load-bearing order: download stores, the RSS refresh spine,
  /// the download coordinator, then the automation passes that take it as their boundary.
  ///
  /// `client` is the Audiobookshelf half's client when there is one; with none, the coordinator
  /// plans device-owned RSS downloads only. `accountId` only scopes diagnostics and the Smart List
  /// claims; the RSS stores themselves ignore it.
  @MainActor
  static func makeAccountFreeServices(
    client: ABSClient?,
    accountId: Int64?,
    database: AppDatabase,
    diagnostics: DiagnosticsStore,
    accountLifecycle: any AccountLifecycle,
    networkConditions: any NetworkConditions,
    feedCredentialStore: any FeedCredentialStoring,
    podcastSettingsReading: any PodcastSettingsReading,
    nativePodcastSubscriptions: any NativePodcastSubscriptionsReading,
    notificationIntent: any RSSNotificationIntentReading,
    notificationScheduler: any RSSLocalNotificationScheduling,
    applicationSupportDirectory: URL?
  ) -> AccountFreeServices {
    let downloads = makeDownloads(
      client: client,
      database: database,
      applicationSupportDirectory: applicationSupportDirectory,
      networkConditions: networkConditions,
      diagnostics: diagnostics,
      feedCredentialStore: feedCredentialStore,
      nativePodcastSubscriptions: nativePodcastSubscriptions,
      notificationIntent: notificationIntent,
      notificationScheduler: notificationScheduler)
    let refresh = makeAccountFreeRefresh(
      accountId: accountId,
      database: database,
      downloadCoordinator: downloads.downloadCoordinator,
      rssActivePlaybackTracker: downloads.rssActivePlaybackTracker,
      rssFeedRefreshCoreCoordinator: downloads.rssFeedRefreshCoreCoordinator,
      accountLifecycle: accountLifecycle,
      networkConditions: networkConditions,
      podcastSettingsReading: podcastSettingsReading,
      nativePodcastSubscriptions: nativePodcastSubscriptions,
      diagnostics: diagnostics)
    return AccountFreeServices(
      downloadCoordinator: downloads.downloadCoordinator,
      downloadStore: downloads.downloadStore,
      downloadFileStore: downloads.downloadFileStore,
      rssDownloadStore: downloads.rssDownloadStore,
      rssFileStore: downloads.rssFileStore,
      rssPodcastRefreshing: downloads.rssPodcastRefreshing,
      rssFeedRefreshCoordinator: refresh.rssFeedRefreshCoordinator,
      rssActivePlaybackTracker: downloads.rssActivePlaybackTracker,
      downloadPreferences: downloads.downloadPreferences,
      rssPodcastAutoDownload: refresh.rssPodcastAutoDownload,
      rssPodcastAutoDownloadReaper: refresh.rssPodcastAutoDownloadReaper,
      smartListDownloadReconciler: refresh.smartListDownloadReconciler,
      smartListDownloadStore: refresh.smartListDownloadStore)
  }

  /// The download stores and the account-lifetime coordinator, which starts its launch reconcile
  /// before the automation passes below take it as their boundary.
  @MainActor
  private static func makeDownloads(
    client: ABSClient?,
    database: AppDatabase,
    applicationSupportDirectory: URL?,
    networkConditions: any NetworkConditions,
    diagnostics: DiagnosticsStore,
    feedCredentialStore: any FeedCredentialStoring,
    nativePodcastSubscriptions: any NativePodcastSubscriptionsReading,
    notificationIntent: any RSSNotificationIntentReading,
    notificationScheduler: any RSSLocalNotificationScheduling
  ) -> (
    downloadStore: DownloadStore,
    downloadFileStore: DownloadFileStore,
    rssDownloadStore: RSSDownloadStore,
    rssFileStore: RSSFileStore,
    downloadPreferences: any DownloadPreferences,
    rssActivePlaybackTracker: RSSActivePlaybackTracker,
    rssPodcastRefreshing: RSSPodcastRefreshing,
    rssFeedRefreshCoreCoordinator: RSSFeedRefreshCoordinator,
    downloadCoordinator: DownloadCoordinator
  ) {
    let stores = makeDownloadStores(
      database: database, applicationSupportDirectory: applicationSupportDirectory)
    let rss = makeRSSRefresh(
      database: database,
      feedCredentialStore: feedCredentialStore,
      networkConditions: networkConditions,
      nativePodcastSubscriptions: nativePodcastSubscriptions,
      notificationIntent: notificationIntent,
      notificationScheduler: notificationScheduler)
    let freeSpaceReporting = FileSystemFreeSpaceReporting(rootURL: stores.rootURL)
    let downloadCoordinator = DownloadCoordinator.make(
      client: client,
      database: database,
      downloadStore: stores.downloadStore,
      downloadFileStore: stores.downloadFileStore,
      backgroundTransferring: BackgroundDownloadHardware.transferring,
      downloadPreferences: stores.downloadPreferences,
      networkConditions: networkConditions,
      diagnostics: diagnostics,
      freeSpaceReporting: freeSpaceReporting,
      rssDownloadStore: stores.rssDownloadStore,
      rssFileStore: stores.rssFileStore,
      feedCredentialStore: feedCredentialStore)

    // `Task.detached`, not `Task`: this runs from `AppEnvironment.init` (`@MainActor`) as well as
    // from background composition, and the sweep/reconciliation must not inherit main-actor
    // isolation. `reconcileAfterLaunch` owns the integrity sweep, which serialises it against
    // transfer completion, deletion and purge.
    Task.detached(priority: .utility) {
      await downloadCoordinator.reconcileAfterLaunch()
    }

    return (
      stores.downloadStore, stores.downloadFileStore, stores.rssDownloadStore, stores.rssFileStore,
      stores.downloadPreferences, rss.tracker, rss.refreshing, rss.coreCoordinator,
      downloadCoordinator
    )
  }

  /// The two download spines and their preferences, all rooted in Application Support.
  @MainActor
  private static func makeDownloadStores(
    database: AppDatabase, applicationSupportDirectory: URL?
  ) -> (
    rootURL: URL,
    downloadStore: DownloadStore,
    downloadFileStore: DownloadFileStore,
    rssDownloadStore: RSSDownloadStore,
    rssFileStore: RSSFileStore,
    downloadPreferences: any DownloadPreferences
  ) {
    // Application Support, never Caches (SECURITY.md). `applicationSupportDirectory` stays a test
    // seam threaded through from `AppEnvironment.init`.
    let downloadsRootURL = DownloadLocations.root(
      applicationSupportDirectory: applicationSupportDirectory
        ?? AppEnvironment.applicationSupportDirectory())
    let downloadStore = try! DownloadStore(database: database)
    let downloadFileStore = try! DownloadFileStore(
      rootURL: downloadsRootURL, fileAttributes: POSIXFileAttributeApplier(), downloadStore: downloadStore)
    let rssDownloadStore = try! RSSDownloadStore(database: database)
    let rssFileStore = try! RSSFileStore(
      rootURL: downloadsRootURL, fileAttributes: POSIXFileAttributeApplier(),
      downloadStore: rssDownloadStore)
    let downloadPreferences = UserDefaultsDownloadPreferences()
    return (
      downloadsRootURL, downloadStore, downloadFileStore, rssDownloadStore, rssFileStore,
      downloadPreferences
    )
  }

  /// The RSS feed refresh spine: the playback tracker its retention sweep consults, the refreshing
  /// service, and the coordinator that runs the pass.
  @MainActor
  private static func makeRSSRefresh(
    database: AppDatabase,
    feedCredentialStore: any FeedCredentialStoring,
    networkConditions: any NetworkConditions,
    nativePodcastSubscriptions: any NativePodcastSubscriptionsReading,
    notificationIntent: any RSSNotificationIntentReading,
    notificationScheduler: any RSSLocalNotificationScheduling
  ) -> (
    tracker: RSSActivePlaybackTracker,
    refreshing: RSSPodcastRefreshing,
    coreCoordinator: RSSFeedRefreshCoordinator
  ) {
    let rssFeedStore = RSSFeedStore(database: database)
    // Constructed before the refresh store so the retention sweep can consult it. The sweep
    // deletes episode rows, and an episode whose playback has just started has no listening
    // history yet to protect it. The process-wide instance, because podcast cloud sync consults
    // the same marker to keep the playing episode's listening ahead of a remote reset.
    let rssActivePlaybackTracker = PodcastCloudSyncComposition.activePlaybackTracker
    let rssPodcastRefreshing = RSSPodcastRefreshing(
      feedStore: rssFeedStore,
      episodeStore: RSSEpisodeStore(
        database: database,
        activeRSSExclusionProvider: { [rssActivePlaybackTracker] in
          rssActivePlaybackTracker.activeEpisodeRowIDs
        }),
      credentialStore: feedCredentialStore,
      recoveryReading: rssFeedStore,
      cloudRefreshObserver: PodcastCloudSyncComposition.refreshRelay)
    let rssFeedRefreshCoreCoordinator = RSSFeedRefreshCoordinator(
      candidates: rssFeedStore,
      refreshing: rssPodcastRefreshing,
      networkConditions: networkConditions,
      nativeSubscriptions: nativePodcastSubscriptions,
      notificationIntent: notificationIntent,
      backgroundCompletion: RSSNotificationDeliveryCoordinator(
        ledger: RSSNotificationLedgerStore(database: database), intent: notificationIntent,
        scheduler: notificationScheduler))
    return (rssActivePlaybackTracker, rssPodcastRefreshing, rssFeedRefreshCoreCoordinator)
  }

  /// The RSS automatic-download pass and reaper, the wrapper every trigger goes through, and the
  /// Smart List download reconciler. Every seam here takes the download boundary built above.
  @MainActor
  private static func makeAccountFreeRefresh(
    accountId: Int64?,
    database: AppDatabase,
    downloadCoordinator: DownloadCoordinator,
    rssActivePlaybackTracker: RSSActivePlaybackTracker,
    rssFeedRefreshCoreCoordinator: RSSFeedRefreshCoordinator,
    accountLifecycle: any AccountLifecycle,
    networkConditions: any NetworkConditions,
    podcastSettingsReading: any PodcastSettingsReading,
    nativePodcastSubscriptions: any NativePodcastSubscriptionsReading,
    diagnostics: DiagnosticsStore
  ) -> (
    rssPodcastAutoDownload: PodcastAutoDownloadCoordinator,
    rssPodcastAutoDownloadReaper: PodcastAutoDownloadReaper,
    rssFeedRefreshCoordinator: RSSRefreshAutomationCoordinator,
    smartListDownloadReconciler: SmartListDownloadReconciler,
    smartListDownloadStore: SmartListDownloadStore
  ) {
    // `.notRequired`: the selection store is the device-owned RSS one, which has no account. The
    // pass still refuses during an account removal; only the signed-in gate is relaxed.
    let rssPodcastAutoDownload = PodcastAutoDownloadCoordinator(
      selecting: RSSPodcastAutoDownloadSelectionStore(database: database),
      planner: downloadCoordinator,
      accountLifecycle: accountLifecycle,
      networkConditions: networkConditions,
      podcastSettingsReading: NativePodcastSettingsStore(database: database),
      lowDiskGating: downloadCoordinator,
      diagnostics: diagnostics,
      accountId: accountId,
      accountRequirement: .notRequired)
    let rssPodcastAutoDownloadReaper = PodcastAutoDownloadReaper(
      reapCandidateProvider: RSSPodcastAutoDownloadReapStore(
        database: database,
        activeEpisodeIDs: { rssActivePlaybackTracker.activeEpisodeRowIDs }),
      purging: downloadCoordinator,
      diagnostics: diagnostics,
      accountId: accountId)
    let rssFeedRefreshCoordinator = RSSRefreshAutomationCoordinator(
      refresh: rssFeedRefreshCoreCoordinator,
      autoDownload: rssPodcastAutoDownload,
      reaper: rssPodcastAutoDownloadReaper,
      nativeSubscriptions: nativePodcastSubscriptions)
    let smartList = makeSmartListDownloads(
      accountId: accountId,
      database: database,
      downloadCoordinator: downloadCoordinator,
      rssActivePlaybackTracker: rssActivePlaybackTracker,
      networkConditions: networkConditions,
      podcastSettingsReading: podcastSettingsReading,
      nativePodcastSubscriptions: nativePodcastSubscriptions,
      diagnostics: diagnostics)
    return (
      rssPodcastAutoDownload, rssPodcastAutoDownloadReaper, rssFeedRefreshCoordinator,
      smartList.reconciler, smartList.store
    )
  }

  /// Per-list Smart List auto-download: the store the reconciler claims through and the reconciler
  /// itself. Account-scoped claims: server episodes are requested under `accountId`, native ones
  /// carry none.
  @MainActor
  private static func makeSmartListDownloads(
    accountId: Int64?,
    database: AppDatabase,
    downloadCoordinator: DownloadCoordinator,
    rssActivePlaybackTracker: RSSActivePlaybackTracker,
    networkConditions: any NetworkConditions,
    podcastSettingsReading: any PodcastSettingsReading,
    nativePodcastSubscriptions: any NativePodcastSubscriptionsReading,
    diagnostics: DiagnosticsStore
  ) -> (store: SmartListDownloadStore, reconciler: SmartListDownloadReconciler) {
    // Native playback is judged by the process-wide tracker, as for eviction.
    let store = SmartListDownloadStore(
      database: database,
      nativeEnabled: { await nativePodcastSubscriptions.isEnabled() },
      activeNativeEpisodeIDs: { rssActivePlaybackTracker.activeEpisodeRowIDs })
    let reconciler = SmartListDownloadReconciler(
      accountID: accountId,
      store: store,
      requesting: downloadCoordinator.requests(from: .smartList),
      networkConditions: networkConditions,
      nativeSettings: NativePodcastSettingsStore(database: database),
      serverSettings: podcastSettingsReading,
      diagnostics: diagnostics)
    return (store, reconciler)
  }
}
