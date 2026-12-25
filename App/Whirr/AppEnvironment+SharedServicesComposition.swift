import ABSApi
import AppModel
import Foundation
import Persistence
import SyncEngine

extension AppEnvironment {
  /// The cached bundle, its optional Audiobookshelf half, and the smart-list, RSS and server-save
  /// readings built over them. `makeSharedServicesComposition` is the runtime graph's only
  /// `sharedServices` call: a second call under the same key would be a cache hit and hide a
  /// duplicate composition, so `init` must never call it separately.
  struct SharedServicesComposition {
    let podcastServices: PodcastBackgroundRefreshHardware.SharedServices
    /// Nil in podcasts-only: the bundle was composed with no Audiobookshelf inputs, so it has no
    /// client and no reachability monitor.
    let audiobookshelf: PodcastBackgroundRefreshHardware.AudiobookshelfServices?
    let smartListServices: SmartListServices
    let rssPodcastReading: RSSPodcastReading
    let nativeEpisodeIDResolving: PersistenceNativeEpisodeIDResolver
    let nativeEpisodeServerSaveStatusReading: any NativeEpisodeServerSaveStatusReading
  }

  @MainActor
  static func makeSharedServicesComposition(
    key: String,
    audiobookshelf: PodcastBackgroundRefreshHardware.AudiobookshelfInputs?,
    feedCredentialStore: any FeedCredentialStoring,
    database: AppDatabase,
    diagnostics: DiagnosticsStore,
    accountLifecycle: any AccountLifecycle,
    appLifecycle: ScenePhaseAppLifecycle,
    networkConditions: NetworkConditionsReducer,
    podcastSettingsReading: any (PodcastSettingsReading & PodcastSettingsWriting),
    nativePodcastSubscriptions: any NativePodcastSubscriptionsReading,
    notificationIntent: PodcastNotificationPreference,
    notificationScheduler: any RSSLocalNotificationScheduling,
    applicationSupportDirectory: URL?
  ) -> SharedServicesComposition {
    // `AccountServerTimeObserver` is the SyncEngine-owned `ServerDateObserving` conformance (ABSApi
    // may not import Persistence): each response's `Date` header feeds the per-account server-clock
    // offset read by `ResolutionCenter`'s skew confirmations and the session-upload clamp.
    //
    // The account-lifetime download and auto-download services also come from this cache, shared
    // with `PodcastBackgroundRefreshHardware.handle()`, so a background wake builds no second copy.
    let podcastServices = PodcastBackgroundRefreshHardware.sharedServices(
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
      applicationSupportDirectory: applicationSupportDirectory)
    // One instance for both consumers: the Smart Lists surfaces and the run model playback
    // composes below.
    let smartListServices = Self.makeSmartListServices(
      database: database, nativeSubscriptions: nativePodcastSubscriptions,
      client: podcastServices.audiobookshelf?.client,
      showRefresh: podcastServices.audiobookshelf?.showRefresh,
      downloads: podcastServices.accountFree.smartListDownloadReconciler)
    let rssPodcastReading = RSSPodcastReading(database: database)
    // Device-owned rows, so the resolver is live signed in or out; the account gate below is what
    // keeps a signed-out composition from reporting any server-save status.
    let nativeEpisodeIDResolving = PersistenceNativeEpisodeIDResolver(database: database)

    let nativeEpisodeServerSaveStatusReading: any NativeEpisodeServerSaveStatusReading =
      audiobookshelf?.accountId == nil
      ? NoOpNativeEpisodeServerSaveStatusReading()
      : NativeEpisodeServerSaveStatusProjection(
        database: database, nativeSubscriptionsReading: nativePodcastSubscriptions)

    return SharedServicesComposition(
      podcastServices: podcastServices,
      audiobookshelf: podcastServices.audiobookshelf,
      smartListServices: smartListServices,
      rssPodcastReading: rssPodcastReading,
      nativeEpisodeIDResolving: nativeEpisodeIDResolving,
      nativeEpisodeServerSaveStatusReading: nativeEpisodeServerSaveStatusReading)
  }
}
