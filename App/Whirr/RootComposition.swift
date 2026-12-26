import AppModel
import Foundation
import Persistence
import SyncEngine

/// Everything `RootView` renders from, composed as one unit: the `AppEnvironment` and the models
/// that depend only on it (unlike `browseModel`/`searchModel`, which wait on
/// `RootModel.resolveLibraryIfAuthenticated()`). `AppRuntime` owns it, composing the launch graph
/// once and replacing it at the two account boundaries, as `SyncEngine`/`CoverImageClient` bind to
/// a server config at construction.
///
/// Never build one from a view's `init` or a `@State` default: SwiftUI constructs `RootView` in
/// its render loop far more often than it keeps one (see `DeferredModel`), and each surplus graph
/// costs an `AVQueuePlayer`, a keychain read, `AccountDAO.fetch()`, a `SyncEngine` and the
/// synchronous main-thread launch-recovery writes in `OutboxStore.init` and `DownloadStore.init`.
/// `PlaybackHardware.shared`, the process-lifetime singleton, is not part of a composition.
@MainActor
final class RootComposition {
  let environment: AppEnvironment
  let root: RootModel
  /// Unlike `browseModel`/`searchModel` (`RootModel`, gated behind a resolved library id),
  /// `HomeModel` needs only `homeReading`/`sync`, both known as soon as `AppEnvironment` exists.
  let homeModel: HomeModel
  let podcastListeningModel: HomeModel
  let podcastLatestModel: HomeMoreModel
  /// One model behind both Home's card and the Stats screen, so opening the screen shows the
  /// figures the card already has while its refresh runs.
  let listeningStatsModel: ListeningStatsModel
  /// The one durable-order model shared by the Podcasts root's Your Shows preview and the pushed
  /// `.podcastShows` all-shows page. Composed once so the two surfaces never open separate
  /// observations and disagree about order.
  let podcastShowsOrderedModel: PodcastShowsModel
  /// The device-owned subscription collection shared by the Podcasts root and its all-shows page.
  let nativePodcastShowsModel: NativePodcastShowsModel
  /// One add-feed state machine for this account graph; its RSS subscriptions themselves remain
  /// device-owned and survive graph rebuilds and logout.
  let searchDiscovery: AddFeedModel
  let addFeedModel: AddFeedModel
  let subscriptionOPMLModel: PodcastSubscriptionOPMLModel
  /// The local direct-feed search: the podcasts-only Search tab's model, and the connected
  /// Search's direct-feed sections. Composed once per graph, so its query and results survive
  /// `RootView`'s reconstruction and a tab switch.
  let podcastSearchModel: PodcastSearchModel
  let podcastNotificationSettingsModel: PodcastNotificationSettingsModel
  let rssNotificationRouteResolver: RSSNotificationRouteResolver
  /// The one download projection every browse/search/home row and context menu reads. Rebuilt
  /// with the rest of the composition on both account boundaries so it never outlives the
  /// database it observes.
  let downloadStatus: DownloadStatusStore
  /// The one finished-state projection every browse row and item-detail screen reads. Rebuilt on
  /// both account boundaries like `downloadStatus`, so it never outlives the database it observes.
  let finishedStatus: FinishedStatusStore
  /// The one item-action model behind every long-press menu.
  let actions: ItemActionsModel
  let logoutPreflight: any LogoutPreflighting
  let discoveryBinding: WidgetBindingIdentity?
  let voiceQueue: VoiceQueueActions?
  /// The current account's AppModel facade for Siri playback controls. The process router holds
  /// this weakly, so the composition must retain it for exactly the authenticated graph's
  /// lifetime. Setup and interrupted-removal compositions keep it nil and explicitly unbind.
  let voicePlaybackActions: VoicePlaybackActions?
  /// The smart list widget's run starter, held here because the Siri router holds it weakly.
  let smartListPlayback: SmartListPlaybackAdapter?
  let companionPlaybackActions: CompanionPlaybackActions?
  let watchCataloguePublisher: WatchCataloguePublisher?
  /// The widget snapshot publisher for this graph's binding; nil for setup and removal, for a
  /// podcasts-only graph whose device token cannot be read yet, and in a test graph composed
  /// without a widget runtime.
  let widgetSnapshotPublisher: WidgetSnapshotPublisher?
  /// The shell recovery indicator/sheet's UI-side presentation. `nil` on the setup-only
  /// composition, where `environment.authRecoveryModel` is `nil` because no authenticated client
  /// exists yet. Composed once with `environment` so its `isSheetPresented`/`username` state
  /// survives `RootView`'s frequent reconstruction and resets only on a login/logout boundary.
  let authRecoveryPresentation: AuthRecoveryPresentation?
  let endpointSwitchCoordinator: EndpointSwitchCoordinator?
  let serverAddressesModel: ServerAddressesModel?
  /// The Smart Lists models, carried to every surface through the environment. Nil on the setup
  /// and removal compositions.
  let smartLists: SmartListsAccess?

  /// `database`/`applicationSupportDirectory` are forwarded straight to `AppEnvironment` and exist
  /// for the same reason they do there: tests compose this real graph against an isolated
  /// in-memory store and a temporary storage root.
  convenience init(
    hardware: PlaybackHardware,
    mode: AppEnvironment.Mode,
    database: AppDatabase,
    accountState: AccountLaunchState? = nil,
    applicationSupportDirectory: URL? = nil,
    continuing: RuntimePlayback? = nil
  ) {
    self.init(
      hardware: hardware, mode: mode, database: database, accountState: accountState,
      applicationSupportDirectory: applicationSupportDirectory,
      watchCompanionRuntime: .shared, widgetRuntime: .shared, continuing: continuing)
  }

  init(
    hardware: PlaybackHardware,
    mode: AppEnvironment.Mode,
    database: AppDatabase,
    accountState: AccountLaunchState? = nil,
    applicationSupportDirectory: URL? = nil,
    watchCompanionRuntime: WatchCompanionRuntime?,
    widgetRuntime: WidgetRuntime? = nil,
    deviceInstallIdentity: (any DeviceInstallIdentity)? = nil,
    focusPlaybackSpeed: FocusPlaybackSpeedState? = nil,
    continuing: RuntimePlayback? = nil
  ) {
    let environment = launchSpan("composition.environment") {
      AppEnvironment(
        hardware: hardware,
        mode: mode,
        database: database,
        accountState: accountState,
        applicationSupportDirectory: applicationSupportDirectory, continuing: continuing)
    }
    self.environment = environment
    endpointSwitchCoordinator = environment.endpointSwitchCoordinator
    serverAddressesModel = environment.serverAddressesModel
    hardware.setRemoteCommandsEnabled(environment.composition.hasPlaybackGraph)

    let dependencies = environment.dependencies
    // The Focus filter's speed outlives every graph, so each new rate coordinator starts under it
    // and then receives later deliveries.
    // Defaulted here rather than in the signature: a default argument is evaluated nonisolated.
    let focusPlaybackSpeed = focusPlaybackSpeed ?? .shared
    let root = launchSpan("composition.rootModel") {
      RootModel(
        dependencies: dependencies, focusSpeed: focusPlaybackSpeed.focusSpeed,
        continuing: environment.runtimePlayback?.model)
    }
    launchMark("composition.rootModel.end")
    self.root = root
    environment.runtimePlayback?.model = root.playback
    focusPlaybackSpeed.bind(root.playbackRate)
    // The lock screen and CarPlay share the process-lifetime remote-command adapter, so it is
    // pointed at this account's rate coordinator on each rebuild, as `AppEnvironment` does for the
    // stream-authorization renewer.
    hardware.bindPlaybackRateCoordinator(root.playbackRate)
    hardware.bindPlaybackAvailability(
      playback: root.playback, connectivityModel: environment.connectivityModel)
    root.offlinePrompt.bind(to: environment.connectivityModel)
    root.playback.podcastCutSettings = environment.podcastCutStore
    hardware.bindVoiceBoostShows(
      settings: environment.voiceBoostShowSettings, playback: root.playback)
    if environment.composition.hasPlaybackGraph {
      let voicePlaybackActions = VoicePlaybackActions(
        playback: root.playback,
        player: dependencies.player,
        canPlayPlayback: dependencies.canPlayPlayback,
        bookmarkStore: dependencies.playbackBookmarkStoring,
        audioBookmarks: dependencies.audioBookmarkIntents,
        defaultBookmarkTitle: PlayerBookmarkPresentation.defaultTitle)
      self.voicePlaybackActions = voicePlaybackActions
      // The router holds both weakly; this composition owns them.
      let smartListPlayback = environment.smartListServices.map { _ in
        SmartListPlaybackAdapter(playback: root.playback)
      }
      self.smartListPlayback = smartListPlayback
      hardware.siriPlaybackActionRouter.bind(voicePlaybackActions, smartLists: smartListPlayback)
    } else {
      voicePlaybackActions = nil
      smartListPlayback = nil
      hardware.siriPlaybackActionRouter.unbind()
    }
    let runtimeAccount: (record: AccountRecord, identity: AccountIdentity)? =
      environment.composition == .runtime
      ? (try? AccountDAO(database: database).fetch()).flatMap { record in
        AccountIdentity(record: record).map { (record, $0) }
      }
      : nil
    // Independent of the Watch: the widgets publish whether or not one is paired. The connected
    // app binds the account; podcasts-only binds this device's Keychain install token. An
    // unreadable token (before first unlock) binds nothing and leaves the last publication in
    // place, which is the same device's.
    let widgetBinding: WidgetBindingIdentity?
    switch environment.composition {
    case .runtime:
      widgetBinding = runtimeAccount.map { WidgetBindingIdentity.account($0.identity) }
    case .podcastsOnly:
      let identity: any DeviceInstallIdentity =
        deviceInstallIdentity ?? PodcastCloudSyncComposition.installIdentity
      widgetBinding =
        widgetRuntime == nil ? nil : Self.deviceWidgetBinding(identity.currentToken())
    case .setup, .removalPending:
      widgetBinding = nil
    }
    discoveryBinding = widgetBinding
    if #available(iOS 27.0, *), widgetBinding != nil {
      let queue = VoiceQueueActions(
        listeningQueue: dependencies.listeningQueueStoring, episodeIntents: root.podcastEpisodeIntents)
      voiceQueue = queue
      hardware.siriPlaybackActionRouter.voiceQueue = queue
    } else {
      voiceQueue = nil
    }
    if let widgetBinding {
      widgetSnapshotPublisher = widgetRuntime?.bind(
        identity: widgetBinding, dependencies: dependencies, playback: root.playback,
        artwork: environment.artworkClient, smartLists: environment.smartListServices,
        applicationSupportDirectory: applicationSupportDirectory)
    } else {
      widgetSnapshotPublisher = nil
      if environment.composition != .podcastsOnly {
        widgetRuntime?.unbind(applicationSupportDirectory: applicationSupportDirectory)
      }
    }
    if let runtime = watchCompanionRuntime, let runtimeAccount {
      let (record, identity) = runtimeAccount
      let actions = CompanionPlaybackActions(
        playback: root.playback, player: dependencies.player,
        canPlayPlayback: dependencies.canPlayPlayback)
      companionPlaybackActions = actions
      watchCataloguePublisher = runtime.bind(
        actions: actions, dependencies: dependencies, playback: root.playback, identity: identity,
        accountRecord: record, artwork: environment.artworkClient,
        audioActivationWasRefused: { [weak engine = hardware.engine] in
          guard let result = engine?.lastSessionActivation else { return false }
          return !result.configurationSucceeded || !result.activationSucceeded
        })
    } else {
      companionPlaybackActions = nil
      watchCataloguePublisher = nil
      watchCompanionRuntime?.unbind()
      // Received episodes play on the Watch with no account (ADR 0022), so podcasts-only still
      // asks a playing Watch to pause before the phone starts.
      if environment.composition == .podcastsOnly {
        watchCompanionRuntime?.bindPodcastsOnly(
          actions: CompanionPlaybackActions(
            playback: root.playback, player: dependencies.player,
            canPlayPlayback: dependencies.canPlayPlayback),
          playback: root.playback)
      }
    }
    launchMark("composition.bindings.end")
    homeModel = HomeModel(
      home: dependencies.homeReading, sync: dependencies.sync,
      savedShelf: dependencies.savedShelfReading,
      finishedReader: dependencies.savedShelfReading as? any RecentlyFinishedReading,
      nativeContinueListening: dependencies.nativeContinueListeningReading,
      nativeSubscriptions: dependencies.nativePodcastSubscriptionsReading)
    podcastListeningModel = HomeModel(
      home: dependencies.homeReading, sync: dependencies.sync, filter: .podcasts,
      savedShelf: dependencies.savedShelfReading,
      nativeContinueListening: dependencies.nativeContinueListeningReading,
      nativeSubscriptions: dependencies.nativePodcastSubscriptionsReading)
    podcastLatestModel = HomeMoreModel(
      section: .newEpisodes, filter: .podcasts,
      home: dependencies.homeReading, sync: dependencies.sync,
      nativeLatestEpisodes: dependencies.nativeLatestPodcastEpisodesReading,
      nativeSubscriptions: dependencies.nativePodcastSubscriptionsReading)
    listeningStatsModel = ListeningStatsModel(
      stats: dependencies.listeningStatsAccess,
      uploadDrain: { [drain = environment.requestLocalSessionUploadDrain] in await drain() })
    podcastShowsOrderedModel = PodcastShowsModel(
      ordering: dependencies.podcastShowOrdering, library: dependencies.library,
      sync: dependencies.sync)
    nativePodcastShowsModel = NativePodcastShowsModel(
      reading: dependencies.nativePodcastShowsReading,
      ordering: dependencies.nativePodcastShowOrdering,
      subscriptions: dependencies.nativePodcastSubscriptionsReading,
      recoveryReading: dependencies.nativeFeedRecoveryReading,
      unfollowing: root.nativePodcastUnfollowing)
    addFeedModel = AddFeedModel(
      previews: dependencies.feedPreviewProviding,
      following: dependencies.nativeFeedFollowing,
      directory: dependencies.podcastDirectorySearching)
    searchDiscovery = AddFeedModel(
      previews: dependencies.feedPreviewProviding,
      following: dependencies.nativeFeedFollowing,
      directory: dependencies.podcastDirectorySearching)
    podcastSearchModel = PodcastSearchModel(reading: dependencies.rssSearchReading)
    subscriptionOPMLModel = PodcastSubscriptionOPMLModel(
      previews: dependencies.feedPreviewProviding,
      following: dependencies.nativeFeedFollowing,
      exporter: dependencies.nativeSubscriptionOPMLExporter)
    podcastNotificationSettingsModel = PodcastNotificationSettingsModel(
      preference: NotificationIntentAccess(
        reading: dependencies.notificationIntentReading,
        writing: dependencies.notificationIntentWriting),
      authorizer: dependencies.localNotificationAuthorizer,
      lifecycle: dependencies.rssNotificationLifecycle)
    rssNotificationRouteResolver = RSSNotificationRouteResolver(database: database)
    let downloadStatus = DownloadStatusStore(downloadReading: dependencies.downloadReading)
    self.downloadStatus = downloadStatus
    // Refuses a start that has no network and no audio on disk before it closes the current
    // session. With no connectivity model, reachability stays `.unknown`, which refuses nothing.
    root.playback.serverReachability = { [connectivity = environment.connectivityModel] in
      connectivity?.reachability ?? .unknown
    }
    root.playback.isUnplayableOffline = OfflinePlayability.startGate(
      reachability: root.playback.serverReachability, downloadStatus: downloadStatus)
    finishedStatus = FinishedStatusStore(library: dependencies.library)
    actions = ItemActionsModel(
      downloadStatus: downloadStatus,
      downloadIntents: dependencies.downloadIntents,
      progressIntents: dependencies.itemProgressIntents,
      extrasAccess: dependencies.extrasAccess,
      listeningQueue: dependencies.listeningQueueStoring,
      episodeIntents: root.podcastEpisodeIntents,
      savedShelf: dependencies.savedShelfStoring,
      savedStatus: root.savedStatus,
      continueListeningVisibility: root.continueListeningVisibility,
      ebookDelivery: dependencies.ebookDelivery,
      activeSmartListName: { [run = root.smartListRun, playback = root.playback] in
        ListeningQueueCopy.playNextPlaysAfter(
          listName: run.activeListName, upNextAfterChapter: playback.upNextAfterChapter)
      })
    logoutPreflight = PlaybackLogoutPreflight(
      playback: root.playback, hardware: hardware,
      notifications: dependencies.rssNotificationLifecycle,
      watchCompanionRuntime: watchCompanionRuntime, widgetRuntime: widgetRuntime)
    authRecoveryPresentation = environment.authRecoveryModel.map(AuthRecoveryPresentation.init)
    smartLists = environment.makeSmartListsAccess(playback: root.playback)
    // The stats widget redraws when Home or the Stats screen fetches; nothing fetches for it.
    widgetSnapshotPublisher?.observeStats(listeningStatsModel)
  }

  /// The device binding for a widget publication, or nil when the Keychain cannot be read yet
  /// (before first unlock) or holds no usable token.
  private static func deviceWidgetBinding(
    _ read: DeviceInstallTokenRead
  ) -> WidgetBindingIdentity? {
    guard case .token(let token) = read else { return nil }
    return .device(installToken: token)
  }
}

/// App-side composition of the Core playback preflight with process-wide system integrations.
/// Settings invokes this once before `AccountLifecycle.logout()`; the model stops/quiesces first,
/// then this boundary clears Now Playing and detaches remote commands.
@MainActor
final class PlaybackLogoutPreflight: LogoutPreflighting {
  private let playback: PlaybackModel
  private let hardware: PlaybackHardware
  private let watchCompanionRuntime: WatchCompanionRuntime?
  private let widgetRuntime: WidgetRuntime?
  private let notifications: any RSSNotificationLifecycleHandling

  init(
    playback: PlaybackModel, hardware: PlaybackHardware,
    notifications: any RSSNotificationLifecycleHandling = NoOpRSSNotificationLifecycle(),
    watchCompanionRuntime: WatchCompanionRuntime? = nil,
    widgetRuntime: WidgetRuntime? = nil
  ) {
    self.playback = playback
    self.hardware = hardware
    self.watchCompanionRuntime = watchCompanionRuntime
    self.widgetRuntime = widgetRuntime
    self.notifications = notifications
  }

  func prepareForLogout() async {
    await playback.prepareForLogout()
    watchCompanionRuntime?.unbind()
    widgetRuntime?.unbind()
    hardware.prepareForLogout()
    await notifications.disarm(feedID: nil)
  }

  /// Called only once a sign-out has completed. The account's saved Audiobookshelf inventory goes;
  /// doing this in `prepareForLogout` would drop it when a later `logout()` throws and the user is
  /// still signed in. RSS episodes on the Watch stay.
  func accountRemoved() async {
    watchCompanionRuntime?.clearAudiobookshelfSendForAccountChange()
  }
}
