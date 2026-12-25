import AppModel
import Foundation
import Persistence
import SyncEngine

extension AppEnvironment {
  /// The device-owned services one runtime graph shares: `nativePodcastSubscriptions` gates
  /// Smart Lists and both subscription slots, `podcastSettingsAccess` is the instance handed to
  /// `sharedServices`, and `networkConditions` reaches the playback, library-cache and
  /// download-automation compositions and the `AppDependencies` slot as one object.
  ///
  /// `NetworkConditionsReducer.init` starts the path and power observers, so this type is built at
  /// the head of the runtime graph, before `sharedServices`.
  struct DeviceServicesComposition {
    let networkConditions: NetworkConditionsReducer
    /// The reading every consumer sees. Podcasts-only supplies the default-on no-op instead of the
    /// stored preference, so the mode's shows and refresh stay available whatever the connected
    /// app last stored.
    let nativePodcastSubscriptions: any NativePodcastSubscriptionsReading
    /// The writing slot. Podcasts-only supplies a no-op, so nothing in the mode can persist a change
    /// to the stored preference the connected app will read again.
    let nativePodcastSubscriptionsWriting: any NativePodcastSubscriptionsWriting
    /// The reading's current value without awaiting, for `SmartListContinuation`'s synchronous
    /// availability closures.
    let nativeSubscriptionsEnabledNow: @Sendable () -> Bool
    let notificationIntent: PodcastNotificationPreference
    let notificationLifecycle: RSSNotificationLifecycleCoordinator
    let podcastSettingsAccess: any (PodcastSettingsReading & PodcastSettingsWriting)
    let itemPlaybackSettingsAccess: any (ItemPlaybackSettingsReading & ItemPlaybackSettingsWriting)
  }

  /// Takes the owner rather than `AudiobookshelfContext`: this factory runs before the
  /// shared-services bundle exists, and the context is built from that bundle.
  @MainActor
  static func makeDeviceServicesComposition(
    database: AppDatabase,
    owner: RuntimeOwner,
    defaults: UserDefaults,
    networkConditions: NetworkConditionsReducer
  ) -> DeviceServicesComposition {
    let notificationIntent = PodcastNotificationPreference(defaults: defaults)
    let notificationLifecycle = RSSNotificationLifecycleCoordinator(
      ledger: RSSNotificationLedgerStore(database: database),
      scheduler: PodcastLocalNotificationCenter.shared)

    // Device-owned by design: logout rebuilds the account graph without deleting the preference
    // or RSS rows. The mode holds subscriptions on without reading or writing that preference.
    let nativePodcastSubscriptions: any NativePodcastSubscriptionsReading
    let nativePodcastSubscriptionsWriting: any NativePodcastSubscriptionsWriting
    let nativeSubscriptionsEnabledNow: @Sendable () -> Bool
    if owner.isPodcastsOnly {
      nativePodcastSubscriptions = NoOpNativePodcastSubscriptionsReading()
      nativePodcastSubscriptionsWriting = NoOpNativePodcastSubscriptionsWriting()
      nativeSubscriptionsEnabledNow = { true }
    } else {
      let preference = NativePodcastSubscriptionsPreference(defaults: defaults)
      nativePodcastSubscriptions = preference
      nativePodcastSubscriptionsWriting = preference
      nativeSubscriptionsEnabledNow = { preference.isEnabledNow }
    }

    // The account's `PodcastSettingsStore` on the connected path; the device-owned store in
    // podcasts-only. Built before `sharedServices` because that call needs it to construct the
    // shared `PodcastAutoDownloadCoordinator`.
    let podcastSettingsAccess: any (PodcastSettingsReading & PodcastSettingsWriting)
    if owner.isPodcastsOnly {
      podcastSettingsAccess = NativePodcastSettingsStore(database: database)
    } else if let accountId = owner.account?.id {
      podcastSettingsAccess = PodcastSettingsStore(database: database, accountId: accountId)
    } else {
      podcastSettingsAccess = NoOpPodcastSettingsAccess()
    }

    // The account-scoped per-title speed store. The mode routes the typed RSS identities to the
    // device-owned feed settings and leaves the Audiobookshelf half inert.
    let itemPlaybackSettingsAccess: any (ItemPlaybackSettingsReading & ItemPlaybackSettingsWriting)
    if owner.isPodcastsOnly {
      itemPlaybackSettingsAccess = RoutingItemPlaybackSettingsAccess(
        abs: NoOpItemPlaybackSettingsAccess(),
        rss: RSSFeedSettingsStore(database: database))
    } else if let accountId = owner.account?.id {
      let absPlaybackSettings = ItemPlaybackSettingsStore(
        database: database, accountId: accountId)
      let rssPlaybackSettings = RSSFeedSettingsStore(database: database)
      // One coordinator boundary, dispatching typed RSS identities to the device-owned
      // feed settings while retaining the account-scoped ABS store unchanged.
      itemPlaybackSettingsAccess = RoutingItemPlaybackSettingsAccess(
        abs: absPlaybackSettings, rss: rssPlaybackSettings)
    } else {
      itemPlaybackSettingsAccess = NoOpItemPlaybackSettingsAccess()
    }

    return DeviceServicesComposition(
      networkConditions: networkConditions,
      nativePodcastSubscriptions: nativePodcastSubscriptions,
      nativePodcastSubscriptionsWriting: nativePodcastSubscriptionsWriting,
      nativeSubscriptionsEnabledNow: nativeSubscriptionsEnabledNow,
      notificationIntent: notificationIntent,
      notificationLifecycle: notificationLifecycle,
      podcastSettingsAccess: podcastSettingsAccess,
      itemPlaybackSettingsAccess: itemPlaybackSettingsAccess)
  }
}
