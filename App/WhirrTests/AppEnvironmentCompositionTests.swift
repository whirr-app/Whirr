import ABSApi
import AppModel
import Foundation
import Persistence
import SwiftUI
import SyncEngine
import Testing

@testable import Whirr

/// Composition identity: `AppEnvironment` is rebuilt at login and logout
/// (`RootView.rebuildAfterAuthentication`, `.handleLoggedOut`); a rebuild must never re-register
/// remote commands or build a second `PlayerController`.
///
/// Builds the real production graph on an in-memory database, a temporary storage root and an
/// injected `RemoteCommandRegistering` fake, so none touches user data or `MPRemoteCommandCenter`.
@MainActor
@Suite("Production composition identity", .serialized)
struct AppEnvironmentCompositionTests {

  @Test("an unauthenticated launch composes only the setup services")
  func unauthenticatedLaunchUsesLightweightComposition() throws {
    let fakeCenter = FakeRemoteCommandRegistering()
    let hardware = PlaybackHardware(remoteCommandCenter: fakeCenter)
    let environment = Self.environment(hardware: hardware, mode: .automatic)

    #expect(environment.composition == .setup)
    #expect(environment.dependencies.isRemovalPendingSynchronously() == false)
    // A restored account can be removed from Welcome before any runtime services exist.
    _ = try Self.removalCoordinator(in: environment)
    #expect(environment.dependencies.downloadIntents is NoOpDownloadIntents)
    #expect(environment.dependencies.downloadReading is NoOpDownloadReading)
    #expect(environment.dependencies.storageReading is NoOpStorageReading)
    #expect(
      environment.dependencies.deviceStorageCapacityReading
        is NoOpDeviceStorageCapacityReading)
    #expect(environment.dependencies.homeReading is NoOpHomeReading)
    #expect(environment.dependencies.canPlayPlayback == false)
    #expect(fakeCenter.setterCallCount == 10)
  }

  @Test("a pending removal composes only the removal graph")
  func pendingRemovalUsesRemovalOnlyComposition() throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let database = try AppDatabase.inMemory()
    let journal = AccountRemovalJournalStore(database: database)
    try journal.clear()
    defer { try? journal.clear() }
    try journal.create(
      AccountRemovalJournalRecord(
        serverBaseURL: "https://pending-removal.invalid",
        serverUserId: "pending-removal-user",
        accountRowId: 1,
        downloadsRootRelativePath: "Downloads",
        createdAt: Date()
      ))

    let environment = Self.environment(
      hardware: hardware, mode: .automatic, database: database)

    #expect(environment.composition == .removalPending)
    // `RootModel.init` resolves the shell synchronously, so the removal gate must be readable
    // there. Left at its `{ false }` default, the composition would paint a shell frame over a
    // mid-removal account before the async resume raised the gate.
    #expect(environment.dependencies.isRemovalPendingSynchronously())
    #expect(environment.dependencies.downloadIntents is NoOpDownloadIntents)
    #expect(environment.dependencies.downloadReading is NoOpDownloadReading)
    #expect(environment.dependencies.storageReading is NoOpStorageReading)
    #expect(environment.dependencies.homeReading is NoOpHomeReading)
    #expect(environment.dependencies.podcastReading is NoOpPodcastReading)
    #expect(environment.dependencies.podcastRefreshing is NoOpPodcastRefreshing)
    #expect(environment.dependencies.sync is SetupSyncCoordinator)
    #expect(environment.authRecoveryModel == nil)
    guard let account = environment.dependencies.account as? AccountLifecycleService else {
      Issue.record("expected the removal-only AccountLifecycleService")
      return
    }
    let removalCoordinator = Mirror(reflecting: account).children.first(where: {
      $0.label == "removalCoordinator"
    })
    #expect(removalCoordinator.map { Mirror(reflecting: $0.value).children.count } == 1)
  }

  @Test("PlaybackHardware registers every remote command exactly once at construction")
  func remoteCommandRegistersExactlyOnce() {
    let fakeCenter = FakeRemoteCommandRegistering()
    _ = PlaybackHardware(remoteCommandCenter: fakeCenter)

    // One `set*Handler` call per command that `RemoteCommandAdapter.register()` wires: play, pause,
    // toggle, stop, skip forward and backward, next and previous track, change position and change
    // rate.
    #expect(fakeCenter.setterCallCount == 10)
  }

  @Test("two independent PlaybackHardware instances never share a player or engine")
  func distinctHardwareInstancesAreIndependent() {
    let first = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let second = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())

    #expect(ObjectIdentifier(first.player) != ObjectIdentifier(second.player))
    #expect(ObjectIdentifier(first.engine) != ObjectIdentifier(second.engine))
  }

  @Test("rebuilding AppEnvironment against the same hardware reuses one player and never re-registers remote commands")
  func appEnvironmentRebuildReusesSharedHardware() {
    let fakeCenter = FakeRemoteCommandRegistering()
    let hardware = PlaybackHardware(remoteCommandCenter: fakeCenter)
    #expect(fakeCenter.setterCallCount == 10)

    // Mirrors `RootView.rebuildAfterAuthentication` and `.handleLoggedOut`: a fresh
    // `AppEnvironment` over the same shared `hardware`.
    let firstEnvironment = Self.environment(hardware: hardware)
    let secondEnvironment = Self.environment(hardware: hardware)

    #expect(fakeCenter.setterCallCount == 10)
    #expect(fakeCenter.removeAllTargetsCallCount == 0)

    let firstPlayer = firstEnvironment.dependencies.player as AnyObject
    let secondPlayer = secondEnvironment.dependencies.player as AnyObject
    #expect(ObjectIdentifier(firstPlayer) == ObjectIdentifier(secondPlayer))
    #expect(ObjectIdentifier(firstPlayer) == ObjectIdentifier(hardware.player))
  }

  @Test("the root composition wires the process-wide logout preflight into settings")
  func rootCompositionWiresLogoutPreflight() throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let composition = RootComposition(
      hardware: hardware, mode: .runtime, database: try AppDatabase.inMemory(), watchCompanionRuntime: nil)

    #expect(composition.logoutPreflight is PlaybackLogoutPreflight)
  }

  // MARK: - Downloads/resolution/removal production graph

  @Test("AppDependencies wires the real download, resolution and removal conformances, not the no-op defaults")
  func downloadAndResolutionDependenciesAreRealConformances() {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let environment = Self.environment(hardware: hardware)

    // Signed out, the smart-list wrapper sits over the playback-closing one.
    let smartDeclining = environment.dependencies.downloadIntents as? SmartListDecliningDownloadIntents
    let closing = smartDeclining?.wrapped as? PlaybackClosingDownloadIntents
    #expect(closing?.wrapped is DownloadCoordinator)
    #expect(environment.dependencies.resolutionCenterAccess is ResolutionCenter)
    #expect(environment.dependencies.account is AccountLifecycleService)
    #expect((environment.dependencies.downloadReading is NoOpDownloadReading) == false)
    #expect((environment.dependencies.storageReading is NoOpStorageReading) == false)
    #expect(
      environment.dependencies.deviceStorageCapacityReading
        is FileSystemDeviceStorageCapacityReader)
    #expect((environment.dependencies.downloadPreferences is NoOpDownloadPreferences) == false)
  }

  // MARK: - Platform baseline (B10)

  @Test("the runtime graph's sync, playback and artwork boundaries are the live instances")
  func runtimeCompositionUsesLiveBaselineSlots() throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let environment = Self.environment(
      hardware: hardware, mode: .runtime, database: try Self.authenticatedDatabase())

    // These three are the boundaries a no-op default used to hide. If a future default returns,
    // the runtime graph runs with a dead sync, playback or cover-cache boundary and nothing fails.
    #expect(environment.dependencies.sync is SyncEngine)
    #expect(environment.dependencies.playbackSync is StreamConfiguringPlaybackSyncing)
    #expect(environment.dependencies.artworkCacheAccess is ArtworkCacheService)
    #expect((environment.dependencies.sync is SetupSyncCoordinator) == false)
    #expect((environment.dependencies.playbackSync is InertPlaybackSync) == false)
    #expect((environment.dependencies.artworkCacheAccess is NoOpArtworkCacheAccess) == false)
    #expect(environment.dependencies.canPlayPlayback)
  }

  @Test("the removal graph builds from the inert platform baseline")
  func removalCompositionUsesThePlatformBaseline() throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let database = try AppDatabase.inMemory()
    let journal = AccountRemovalJournalStore(database: database)
    try journal.clear()
    defer { try? journal.clear() }
    try journal.create(
      AccountRemovalJournalRecord(
        serverBaseURL: "https://baseline-removal.invalid",
        serverUserId: "baseline-removal-user",
        accountRowId: 1,
        downloadsRootRelativePath: "Downloads",
        createdAt: Date()))

    let environment = Self.environment(
      hardware: hardware, mode: .automatic, database: database)

    #expect(environment.composition == .removalPending)
    // `platform(...)` carries the no-op boundaries this graph is allowed to use.
    #expect(environment.dependencies.sync is SetupSyncCoordinator)
    #expect(environment.dependencies.playbackSync is InertPlaybackSync)
    #expect(environment.dependencies.artworkCacheAccess is NoOpArtworkCacheAccess)
    #expect(environment.dependencies.downloadIntents is NoOpDownloadIntents)
    #expect(environment.dependencies.downloadReading is NoOpDownloadReading)
    #expect(environment.dependencies.serverAccountReading is NoOpServerAccountReading)
    #expect(environment.dependencies.librarySelectionReading is NoOpLibrarySelectionStore)
    #expect(environment.dependencies.librarySelectionWriting is NoOpLibrarySelectionStore)
    #expect(environment.dependencies.canPlayPlayback == false)
    // The one slot the removal graph overrides, so the launch gate is readable synchronously.
    #expect(environment.dependencies.isRemovalPendingSynchronously())
  }

  @Test("the setup graph adds its selection and notification extras to the baseline")
  func setupCompositionAddsItsExtrasToTheBaseline() {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let environment = Self.environment(hardware: hardware, mode: .automatic)

    #expect(environment.composition == .setup)
    #expect(environment.dependencies.librarySelectionReading is LibrarySelectionStore)
    #expect(environment.dependencies.librarySelectionWriting is LibrarySelectionStore)
    #expect(environment.dependencies.librarySelectionDiscovery is LibrarySelectionDiscoveryService)
    #expect(
      environment.dependencies.rssNotificationLifecycle is RSSNotificationLifecycleCoordinator)
    // Still inert: the baseline supplies these, and setup must not open account-owned reads.
    #expect(environment.dependencies.sync is SetupSyncCoordinator)
    #expect(environment.dependencies.artworkCacheAccess is NoOpArtworkCacheAccess)
    #expect(environment.dependencies.serverAccountReading is NoOpServerAccountReading)
  }

  // MARK: - Podcasts-only mode

  /// `launchComposition` is the App-side agreement with `RootModel`. It takes account state as
  /// values so every row of the matrix can be pinned here, including the authenticated rows that
  /// would otherwise need a readable Keychain token. The environment tests below build the graphs
  /// for the rows that need no token.
  @Test("the launch composition matrix")
  func launchCompositionMatrix() {
    typealias Row = (
      removal: Bool, mode: AppEnvironment.Mode, authenticated: Bool,
      selection: LibrarySelectionMode?, flag: Bool, expected: AppEnvironment.Composition
    )
    let rows: [Row] = [
      (false, .automatic, false, nil, false, .setup),
      (false, .automatic, false, nil, true, .podcastsOnly),
      (false, .automatic, true, .pending, true, .setup),
      (false, .automatic, true, .pending, false, .setup),
      (false, .automatic, true, .all, true, .runtime),
      (false, .runtime, false, nil, true, .runtime),
      (true, .automatic, true, .all, true, .removalPending),
    ]

    for row in rows {
      #expect(
        AppEnvironment.launchComposition(
          removalIsPending: row.removal,
          mode: row.mode,
          isAuthenticated: row.authenticated,
          selectionMode: row.selection,
          podcastsOnlyModeEnabled: row.flag) == row.expected,
        "\(row)")
    }
  }

  @Test("the podcasts-only flag composes the runtime graph with no Audiobookshelf context")
  func podcastsOnlyFlagWithoutAnAccountComposesTheMode() async throws {
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let database = try AppDatabase.inMemory()

    let environment = Self.environment(
      hardware: hardware,
      mode: .automatic,
      database: database,
      accountState: AccountLaunchState(
        account: nil, removalIsPending: false, podcastsOnlyModeEnabled: true))

    #expect(environment.composition == .podcastsOnly)
    #expect(environment.dependencies.isPodcastsOnlyModeEnabled)

    // Proxies: no server-bound model or engine exists.
    #expect(environment.authRecoveryModel == nil)
    #expect(environment.connectivityModel == nil)
    #expect(environment.endpointSwitchCoordinator == nil)
    #expect(environment.serverAddressesModel == nil)
    #expect(environment.dependencies.sync is SetupSyncCoordinator)
    #expect(environment.dependencies.account is AccountLifecycleService)
    #expect(environment.dependencies.podcastRefreshing is RoutingPodcastRefreshing)

    // DeviceServices row.
    #expect(
      environment.dependencies.itemPlaybackSettingsReading is RoutingItemPlaybackSettingsAccess)
    #expect(environment.dependencies.podcastSettingsReading is NativePodcastSettingsStore)
    #expect(environment.dependencies.podcastSettingsWriting is NativePodcastSettingsStore)
    #expect(await environment.dependencies.nativePodcastSubscriptionsReading.isEnabled())
    #expect(
      environment.dependencies.nativePodcastSubscriptionsWriting
        is NotificationDisarmingNativePodcastSubscriptions)

    // ReaderBoundaries row: the pause analyser keeps its routing settings with no account.
    #expect(environment.trimSilencesShowSettings != nil)
    #expect(environment.voiceBoostShowSettings != nil)

    // DownloadAutomation row.
    #expect(environment.dependencies.listeningQueueStoring is QueueAutoDownload)
    #expect(environment.dependencies.savedShelfStoring is SavedShelfAutoDownload)
    #expect(environment.dependencies.savedShelfReading != nil)
    #expect(environment.dependencies.carPlayBrowseSources.queue is ListeningQueueStore)

    // Storage row: the ceiling is enforced over the device-owned downloads.
    let storageCeilingChild = try #require(
      Mirror(reflecting: environment).children
        .first(where: { $0.label == "storageCeilingCoordinator" })?.value)
    #expect(
      Mirror(reflecting: storageCeilingChild).children.first?.value is StorageCeilingCoordinator)

    // DownloadIntents row: Up Next over the accountless queue, Smart Lists, the playback close,
    // then the coordinator.
    let upNext = try #require(
      environment.dependencies.downloadIntents as? UpNextDecliningDownloadIntents)
    let smartDeclining = try #require(upNext.wrapped as? SmartListDecliningDownloadIntents)
    let closing = try #require(smartDeclining.wrapped as? PlaybackClosingDownloadIntents)
    #expect(closing.wrapped is DownloadCoordinator)

    // Playback row: the RSS coordinator behind the stream-configuring decorator.
    #expect(environment.dependencies.playbackSync is StreamConfiguringPlaybackSyncing)

    // ItemDetail row. The inert server-bound members are pinned in
    // `podcastsOnlyCompositionNoOpSlotsAreServerBound`.
    let listeningStats = try #require(
      environment.dependencies.listeningStatsAccess as? MergedListeningStatsProvider)
    #expect(await listeningStats.refreshListeningStats(trigger: .explicit, beforeFetch: {}))

    // LibraryCache row: real artwork cache, no metadata backfill.
    #expect(environment.dependencies.artworkCacheAccess is ArtworkCacheService)

    // Smart Lists keep their surfaces with no client.
    #expect(environment.smartListServices != nil)

    // Slots.
    #expect(
      environment.dependencies.rssFeedRefreshCoordinator is RSSRefreshAutomationCoordinator)
    #expect(
      environment.dependencies.nativeContinueListeningReading is RSSContinueListeningReading)
    #expect(environment.dependencies.homeReading is DefaultHomeReading)
    #expect(environment.dependencies.downloadReading is DefaultDownloadReading)
    #expect(environment.dependencies.rssDownloadsReading is DefaultRSSDownloadsReading)
    #expect(environment.dependencies.playbackContinuation is SmartListContinuation)
    #expect(environment.dependencies.smartListRun != nil)
    #expect(environment.dependencies.trim != nil)

    // The shared-services cache holds the account-free bundle under the mode's key.
    let cached = try #require(PodcastBackgroundRefreshHardware.cachedServices)
    #expect(cached.key == PodcastBackgroundRefreshHardware.podcastsOnlyKey)
    #expect(cached.value.audiobookshelf == nil)

    // The launch decision agrees and lands on Podcasts, not Home.
    let root = RootModel(dependencies: environment.dependencies)
    #expect(root.navigation.presentation == .podcastsOnly)
    #expect(root.navigation.section == .podcasts)
    #expect(root.navigation.drawnSections == [.podcasts, .shows, .upNext, .search])
    #expect(root.browseModel == nil)
    #expect(root.searchModel == nil)
    #expect(root.nativeSubscriptionsEnabled)
  }

  @Test("a pending removal outranks the podcasts-only flag")
  func pendingRemovalOutranksTheFlag() {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let environment = Self.environment(
      hardware: hardware,
      mode: .automatic,
      accountState: AccountLaunchState(
        account: nil, removalIsPending: true, podcastsOnlyModeEnabled: true))

    #expect(environment.composition == .removalPending)
    #expect(environment.dependencies.isPodcastsOnlyModeEnabled == false)
    #expect(
      RootModel(dependencies: environment.dependencies).navigation.presentation == .removalPending)
  }

  @Test("without the flag an unauthenticated launch still composes setup")
  func flagOffWithoutAnAccountStaysInSetup() {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let environment = Self.environment(
      hardware: hardware,
      mode: .automatic,
      accountState: AccountLaunchState(
        account: nil, removalIsPending: false, podcastsOnlyModeEnabled: false))

    #expect(environment.composition == .setup)
    #expect(environment.dependencies.isPodcastsOnlyModeEnabled == false)
    #expect(RootModel(dependencies: environment.dependencies).navigation.presentation == .setup)
  }

  @Test("an account row without a readable token goes to setup even with the flag set")
  func accountRowWithoutATokenOutranksTheFlag() throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let database = try AppDatabase.inMemory()
    // A restore keeps the row and the flag but not the device-only Keychain token.
    let account = try AccountDAO(database: database).save(
      AccountRecord(
        clientUUID: "orphaned-row",
        serverBaseURL: "https://orphaned-row.invalid",
        serverUserId: "orphaned-user",
        serverVersion: "2.35.1",
        defaultLibraryId: "orphaned-library"))
    let environment = Self.environment(
      hardware: hardware,
      mode: .automatic,
      database: database,
      accountState: AccountLaunchState(
        account: account, removalIsPending: false, podcastsOnlyModeEnabled: true))

    #expect(environment.composition == .setup)
    #expect(environment.dependencies.isPodcastsOnlyModeEnabled == false)
    #expect(RootModel(dependencies: environment.dependencies).navigation.presentation == .setup)
  }

  // MARK: - Podcasts-only counterparts

  @Test("podcasts-only composes the real download and storage services, not setup's inert ones")
  func podcastsOnlyCompositionUsesRealDownloads() {
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let environment = Self.podcastsOnlyEnvironment()

    #expect(environment.composition == .podcastsOnly)
    #expect(environment.dependencies.downloadIntents is UpNextDecliningDownloadIntents)
    #expect(environment.dependencies.downloadReading is DefaultDownloadReading)
    #expect(environment.dependencies.storageReading is DefaultStorageReading)
    #expect(
      environment.dependencies.deviceStorageCapacityReading
        is FileSystemDeviceStorageCapacityReader)
    #expect(environment.dependencies.homeReading is DefaultHomeReading)
    #expect(environment.dependencies.canPlayPlayback)
  }

  @Test("podcasts-only signs out without the setup graph's removal coordinator")
  func podcastsOnlyAccountFallbackHasNoRemovalCoordinator() throws {
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let environment = Self.podcastsOnlyEnvironment()

    // The coordinator verifies the cover cache, widget roots and diagnostics are gone, which a
    // running podcasts-only graph can rewrite mid-removal and strand the journal.
    let service = try #require(environment.dependencies.account as? AccountLifecycleService)
    let stored = try #require(
      Mirror(reflecting: service).children.first(where: { $0.label == "removalCoordinator" })?.value)
    #expect(Mirror(reflecting: stored).children.isEmpty)
  }

  @Test("podcasts-only keeps the selection and notification extras setup adds")
  func podcastsOnlyCompositionKeepsSelectionAndNotificationExtras() {
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let environment = Self.podcastsOnlyEnvironment()

    #expect(environment.dependencies.librarySelectionReading is LibrarySelectionStore)
    #expect(environment.dependencies.librarySelectionWriting is LibrarySelectionStore)
    #expect(environment.dependencies.librarySelectionDiscovery is LibrarySelectionDiscoveryService)
    #expect(
      environment.dependencies.rssNotificationLifecycle is RSSNotificationLifecycleCoordinator)
    #expect(environment.dependencies.sync is SetupSyncCoordinator)
    #expect((environment.dependencies.artworkCacheAccess is NoOpArtworkCacheAccess) == false)
  }

  @Test("podcasts-only leaves the account-owned show order inert")
  func podcastsOnlyCompositionLeavesShowOrderingInert() async {
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let environment = Self.podcastsOnlyEnvironment()

    var iterator = environment.dependencies.podcastShowOrdering.observeShows().makeAsyncIterator()
    #expect(await iterator.next() == nil)
  }

  @Test("podcasts-only builds the device-owned auto-download store and settings")
  func podcastsOnlyCompositionBuildsTheDeviceAutoDownload() {
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let environment = Self.podcastsOnlyEnvironment()

    #expect(environment.dependencies.podcastSettingsReading is NativePodcastSettingsStore)
    #expect(environment.dependencies.podcastSettingsWriting is NativePodcastSettingsStore)
    #expect(environment.dependencies.downloadIntents is UpNextDecliningDownloadIntents)
    let cached = PodcastBackgroundRefreshHardware.cachedServices
    #expect(cached?.key == PodcastBackgroundRefreshHardware.podcastsOnlyKey)
    #expect(cached?.value.audiobookshelf == nil)
  }

  @Test("podcasts-only composes the native Continue Listening reader")
  func podcastsOnlyCompositionBuildsTheNativeContinueListeningReader() {
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let environment = Self.podcastsOnlyEnvironment()

    #expect(environment.dependencies.nativeContinueListeningReading is RSSContinueListeningReading)
  }

  @Test("podcasts-only builds the car's lists from the device's own readers")
  func podcastsOnlyCompositionBuildsNativeCarPlaySources() async throws {
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let sources = Self.podcastsOnlyEnvironment().dependencies.carPlayBrowseSources

    // The queue, followed shows and RSS downloads are the mode's real sources.
    #expect(sources.queue is ListeningQueueStore)
    #expect(sources.followedPodcasts is RSSPodcastReading)
    #expect(sources.followedDownloads is DefaultRSSDownloadsReading)
    // The Audiobookshelf-only members have no source, so a page from each is empty.
    #expect(try await sources.audiobooks.audiobookPage(after: nil, limit: 5).rows.isEmpty)
    #expect(try await sources.entities.entityPage(kind: .author, after: nil, limit: 5).rows.isEmpty)
    #expect(try await sources.serverPodcasts.showPage(after: nil, limit: 5).rows.isEmpty)
    #expect(try await sources.serverDownloads.downloadedAudioPage(after: nil, limit: 5).rows.isEmpty)
  }

  // The mode composes no-op subscription reading and writing that answer "on" without reading
  // the stored preference. The private suite seeds that preference OFF, so a composition that
  // consulted it would report disabled.
  @Test("podcasts-only holds native subscriptions on")
  func podcastsOnlyCompositionHoldsNativeSubscriptionsOn() async {
    let suiteName = "test-\(UUID())"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer {
      PodcastBackgroundRefreshHardware.cachedServices = nil
      defaults.removePersistentDomain(forName: suiteName)
    }
    defaults.set(false, forKey: NativePodcastSubscriptionsPreference.storageKey)
    let environment = Self.podcastsOnlyEnvironment(defaults: defaults)
    #expect(await environment.dependencies.nativePodcastSubscriptionsReading.isEnabled())
  }

  @Test("podcasts-only's no-op slots are exactly the server-bound ones")
  func podcastsOnlyCompositionNoOpSlotsAreServerBound() {
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let dependencies = Self.podcastsOnlyEnvironment().dependencies

    // Server-bound members, and only those.
    #expect(dependencies.sync is SetupSyncCoordinator)
    #expect(dependencies.resolutionCenterAccess is NoOpResolutionCenterAccess)
    #expect(dependencies.extrasAccess is NoOpItemDetailExtrasAccess)
    #expect(dependencies.historyAccess is NoOpListeningHistoryProviding)
    #expect(dependencies.ebookDelivery is NoOpEbookDelivering)
    #expect(dependencies.authorSeriesReading is NoOpAuthorSeriesReading)
    #expect(dependencies.libraryCollections.reading is NoOpLibraryCollectionReading)
    #expect(dependencies.serverAccountReading is NoOpServerAccountReading)
    #expect(dependencies.nativeEpisodeServerSaving is NoOpNativeEpisodeServerSaving)
    #expect(
      dependencies.nativeEpisodeServerSaveBatchSaving is NoOpNativeEpisodeServerSaveBatchSaving)
    #expect(
      dependencies.nativeEpisodeServerSaveRecovering is NoOpNativeEpisodeServerSaveRecovering)
    #expect(
      dependencies.nativeEpisodeServerSaveStatusReading
        is NoOpNativeEpisodeServerSaveStatusReading)
    #expect(
      dependencies.serverPodcastMutationCapabilityReading
        is NoOpServerPodcastMutationCapabilityReading)
    #expect(
      dependencies.serverPodcastAutomationSettingsWriting
        is NoOpServerPodcastAutomationSettingsWriting)
    #expect(dependencies.podcastShowOrdering is NoOpPodcastShowOrdering)
    #expect(dependencies.recentSearchStore is NoOpRecentSearchStoring)

    // Podcast-facing members must never appear in that list.
    #expect((dependencies.podcastReading is NoOpPodcastReading) == false)
    #expect((dependencies.podcastRefreshing is NoOpPodcastRefreshing) == false)
    #expect((dependencies.downloadReading is NoOpDownloadReading) == false)
    #expect((dependencies.homeReading is NoOpHomeReading) == false)
    #expect(dependencies.savedShelfReading != nil)
    #expect((dependencies.savedShelfStoring is NoOpSavedShelfStore) == false)
    #expect((dependencies.listeningQueueStoring is NoOpListeningQueueStore) == false)
  }

  // MARK: - Item detail extras/history (detail-screen-redesign)

  @Test(
    "AppDependencies wires the real ItemDetailExtrasService/ListeningHistoryCoordinator, not the NoOp defaults"
  )
  func detailExtrasAndHistoryDependenciesAreRealConformances() {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let environment = Self.environment(hardware: hardware)

    #expect(environment.dependencies.extrasAccess is ItemDetailExtrasService)
    #expect(environment.dependencies.historyAccess is ListeningHistoryCoordinator)
    #expect((environment.dependencies.extrasAccess is NoOpItemDetailExtrasAccess) == false)
    #expect((environment.dependencies.historyAccess is NoOpListeningHistoryProviding) == false)
  }

  @Test("AppDependencies wires the merged stats provider, not the NoOp default or the bare coordinator")
  func listeningStatsDependencyIsTheMergedProvider() {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let environment = Self.environment(hardware: hardware)

    #expect(environment.dependencies.listeningStatsAccess is MergedListeningStatsProvider)
  }

  // MARK: - Home (phase-4b-home-screen.md T4B.7b)

  @Test("AppDependencies wires the real DefaultHomeReading, not the NoOp default")
  func homeDependencyIsRealConformance() {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let environment = Self.environment(hardware: hardware)

    #expect(environment.dependencies.homeReading is DefaultHomeReading)
    #expect((environment.dependencies.homeReading is NoOpHomeReading) == false)
  }

  /// A missed composition is silent. The merge still runs and the no-op still emits its one empty
  /// value, so Continue Listening never shows a device-owned row. This is the failure the test
  /// pins.
  @Test("runtime composes the device-owned Continue Listening reader, setup keeps the no-op")
  func nativeContinueListeningReaderIsComposedOnlyAtRuntime() {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())

    let runtime = Self.environment(hardware: hardware)
    #expect(runtime.dependencies.nativeContinueListeningReading is RSSContinueListeningReading)

    // The RSS tables survive an account, but a signed-out shell must not open an observation
    // against them.
    let setup = Self.environment(hardware: hardware, mode: .automatic)
    #expect(setup.composition == .setup)
    #expect(setup.dependencies.nativeContinueListeningReading is NoOpNativeContinueListeningReading)
  }

  @Test("runtime composition wires real podcast readers, refresher, and durable queue")
  func podcastDependenciesAreRealConformances() throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let database = try AppDatabase.inMemory()
    _ = try AccountDAO(database: database).save(
      AccountRecord(
        clientUUID: "podcast-composition",
        serverBaseURL: "https://podcast-composition.invalid",
        serverUserId: "podcast-user",
        serverVersion: "2.35.1",
        defaultLibraryId: "podcast-library"))
    let environment = Self.environment(
      hardware: hardware, mode: .runtime, database: database)

    #expect(environment.dependencies.podcastReading is RoutingPodcastReading)
    #expect(environment.dependencies.podcastRefreshing is RoutingPodcastRefreshing)
    #expect(
      environment.dependencies.rssFeedRefreshCoordinator
        is RSSRefreshAutomationCoordinator)
    // One queue store per account graph. The podcast-only pair that once sat beside it is gone, so
    // this is the queue the show screen, the player and item actions share.
    #expect(environment.dependencies.listeningQueueReading is ListeningQueueStore)
    #expect(environment.dependencies.listeningQueueStoring is QueueAutoDownload)
  }

  // MARK: - Server save composition

  @Test("runtime composition wires the real NP12 save coordinator and status projection")
  func signedInCompositionWiresServerSave() throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let database = try AppDatabase.inMemory()
    _ = try AccountDAO(database: database).save(
      AccountRecord(
        clientUUID: "server-save-composition",
        serverBaseURL: "https://server-save-composition.invalid",
        serverUserId: "server-save-user",
        serverVersion: "2.35.1",
        defaultLibraryId: "server-save-library"))
    let environment = Self.environment(
      hardware: hardware, mode: .runtime, database: database)

    #expect(environment.dependencies.nativeEpisodeServerSaving is NativeEpisodeServerSaveCoordinator)
    #expect(
      (environment.dependencies.nativeEpisodeServerSaving is NoOpNativeEpisodeServerSaving) == false)
    #expect(
      environment.dependencies.nativeEpisodeServerSaveRecovering
        is NativeEpisodeServerSaveCoordinator)
    #expect(
      environment.dependencies.nativeEpisodeServerSaveStatusReading
        is NativeEpisodeServerSaveStatusProjection)
    #expect(
      environment.dependencies.serverPodcastMutationCapabilityReading
        is ServerPodcastMutationCapabilityService)
    #expect(
      environment.dependencies.serverPodcastAutomationSettingsWriting
        is ServerPodcastAutomationSettingsService)
    #expect(environment.dependencies.accountIdentityReading is DefaultAccountIdentityReading)
  }

  /// Without an account there is nothing to save to, so every server-save seam stays inert rather
  /// than answering as though a server were reachable.
  @Test("setup composition leaves every NP12 server-save seam inert")
  func signedOutCompositionKeepsServerSaveInert() {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let environment = Self.environment(hardware: hardware, mode: .automatic)

    #expect(environment.composition == .setup)
    #expect(environment.dependencies.nativeEpisodeServerSaving is NoOpNativeEpisodeServerSaving)
    #expect(
      environment.dependencies.nativeEpisodeServerSaveRecovering
        is NoOpNativeEpisodeServerSaveRecovering)
    #expect(
      environment.dependencies.nativeEpisodeServerSaveStatusReading
        is NoOpNativeEpisodeServerSaveStatusReading)
    #expect(
      environment.dependencies.serverPodcastMutationCapabilityReading
        is NoOpServerPodcastMutationCapabilityReading)
    #expect(
      environment.dependencies.serverPodcastAutomationSettingsWriting
        is NoOpServerPodcastAutomationSettingsWriting)
    #expect(environment.dependencies.accountIdentityReading is NoOpAccountIdentityReading)
  }

  /// The coordinator serialises save and remove flights per feed and episode inside one actor. Two
  /// instances would each serialise only against themselves, so the shared-services cache must vend
  /// one per server and account.
  @Test("one save coordinator per server and account, and never shared across accounts")
  func sharedServicesVendsOneSaveCoordinator() throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let database = try AppDatabase.inMemory()
    _ = try AccountDAO(database: database).save(
      AccountRecord(
        clientUUID: "shared-save-composition",
        serverBaseURL: "https://shared-save-composition.invalid",
        serverUserId: "shared-save-user",
        serverVersion: "2.35.1",
        defaultLibraryId: "shared-save-library"))

    let first = Self.environment(hardware: hardware, mode: .runtime, database: database)
    let second = Self.environment(hardware: hardware, mode: .runtime, database: database)

    let firstCoordinator = try #require(
      first.dependencies.nativeEpisodeServerSaving as? NativeEpisodeServerSaveCoordinator)
    let secondCoordinator = try #require(
      second.dependencies.nativeEpisodeServerSaving as? NativeEpisodeServerSaveCoordinator)
    #expect(firstCoordinator === secondCoordinator)
    // The relaunch recovery seam uses the same actor, so recovery serialises against live flights.
    let recovering = try #require(
      first.dependencies.nativeEpisodeServerSaveRecovering as? NativeEpisodeServerSaveCoordinator)
    #expect(recovering === firstCoordinator)
  }

  /// Removal drops this graph from the cache but cannot stop whatever still retains it. The client
  /// it vends is bound to the signed-in account, so a retained copy cannot authenticate as the next
  /// account on this server.
  @Test("the runtime's shared client is bound to the signed-in account and refuses any other")
  func runtimeSharedClientRefusesAReplacementAccount() async throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let database = try AppDatabase.inMemory()
    let account = try AccountDAO(database: database).save(
      AccountRecord(
        clientUUID: "bound-client-composition",
        serverBaseURL: "https://bound-client-composition.invalid",
        serverUserId: "bound-client-user",
        serverVersion: "2.35.1",
        defaultLibraryId: "bound-client-library"))
    let accountId = try #require(account.id)
    let expectedAccount = try account.credentialTokenAccount
    let environment = Self.environment(hardware: hardware, mode: .runtime, database: database)
    let downloadCoordinator = try #require(
      handDownloadCoordinator(environment))
    // Hand removals pass through the Up Next wrapper, the smart-list one, then the pinned-list
    // one; each declines.
    let upNextDeclining = try #require(
      environment.dependencies.downloadIntents as? UpNextDecliningDownloadIntents)
    let smartDeclining = try #require(
      upNextDeclining.wrapped as? SmartListDecliningDownloadIntents)
    #expect(smartDeclining.wrapped is PinnedListDecliningDownloadIntents)

    // A cache hit under the environment's own key. The key names no account, so a miss would
    // compose an unbound client and fail below rather than pass vacuously.
    let server = try ABSServerConfig(url: try #require(URL(string: account.serverBaseURL)))
    let services = PodcastBackgroundRefreshHardware.sharedServices(
      key: AppEnvironment.sharedServicesKey(server: server, accountID: accountId),
      audiobookshelf: PodcastBackgroundRefreshHardware.AudiobookshelfInputs(
        server: server,
        tokenAccount: nil,
        tokenStore: try KeychainTokenStore(),
        customHeaderStore: InMemoryCustomHeaderStore(),
        accountId: accountId,
        clearCachedArtwork: {}),
      feedCredentialStore: InMemoryFeedCredentialStore(),
      database: database,
      diagnostics: DiagnosticsStore(database: database),
      accountLifecycle: AccountLifecycleService(
        tokenStore: try KeychainTokenStore(), accountDAO: AccountDAO(database: database),
        accountEndpointDAO: AccountEndpointDAO(database: database),
        accountRemover: AccountRemover(database: database)),
      appLifecycle: environment.dependencies.appLifecycle,
      networkConditions: NetworkConditionsReducer(path: RealPathObserving(), power: RealPowerObserving()),
      podcastSettingsReading: PodcastSettingsStore(database: database, accountId: accountId),
      nativePodcastSubscriptions: NoOpNativePodcastSubscriptionsReading(),
      notificationIntent: DisabledRSSNotificationIntent(),
      notificationScheduler: NoOpRSSLocalNotificationScheduler())
    let audiobookshelf = try #require(services.audiobookshelf)
    #expect(services.accountFree.downloadCoordinator === downloadCoordinator)
    #expect(audiobookshelf.client.boundAccount == expectedAccount)

    // The refusal is local: it comes before the Keychain read, so no request is built.
    let replacement = try TokenAccount(
      credentialNamespace: "account:replacement-client", userID: "replacement-user")
    await #expect(throws: APIError.cancelled) {
      _ = try await audiobookshelf.client.listLibraries(account: replacement)
    }
  }

  /// Removal's cancel-foreground-sync step is this environment's engine shutdown, so a traversal in
  /// flight at sign-out ends before the purge and the credential wipe.
  @Test("runtime removal shuts down the live sync engine")
  func runtimeRemovalShutsDownTheLiveSyncEngine() async throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let database = try AppDatabase.inMemory()
    _ = try AccountDAO(database: database).save(
      AccountRecord(
        clientUUID: "removal-drain-composition",
        serverBaseURL: "https://removal-drain-composition.invalid",
        serverUserId: "removal-drain-user",
        serverVersion: "2.35.1",
        defaultLibraryId: "removal-drain-library"))
    let environment = Self.environment(hardware: hardware, mode: .runtime, database: database)
    let engine = try #require(environment.dependencies.sync as? SyncEngine)
    let service = try #require(environment.dependencies.account as? AccountLifecycleService)
    // An `Optional` reflects `.some(x)` as one child holding `x`.
    let removalCoordinatorChild = try #require(
      Mirror(reflecting: service).children.first(where: { $0.label == "removalCoordinator" })?.value)
    let removalCoordinator = try #require(
      Mirror(reflecting: removalCoordinatorChild).children.first?.value as? AccountRemovalCoordinator)
    let cancelForegroundSync = try #require(
      Mirror(reflecting: removalCoordinator).children
        .first { $0.label == "cancelForegroundSync" }?.value
        // Core's closure type. This target's approachable concurrency would otherwise spell it
        // `nonisolated(nonsending)` and fail to match.
        as? @concurrent @Sendable () async -> Void)
    #expect(Self.isShutDown(engine) == false)

    await cancelForegroundSync()

    #expect(Self.isShutDown(engine) == true)
  }

  /// A rebuild (login, endpoint switch) composes three outbox stores while the old graph's drainer
  /// may have a row in flight. None of them may requeue it, or a `/sync` is sent twice.
  @Test("composing a graph on a live database leaves an in-flight outbox row sending")
  func compositionLeavesAnInFlightOutboxRowSending() throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let database = try Self.authenticatedDatabase()
    let accountID = try #require(try AccountDAO(database: database).fetch()?.id)
    let liveStore = try OutboxStore(database: database)
    let operationID = try #require(
      try liveStore.enqueueProgress(
        accountId: accountID, entityKey: "item:in-flight", podcastEpisodeId: nil,
        coalescingKey: "session-in-flight", localSequence: 1,
        payload: OutboxProgressPayload(currentTime: 30, isFinished: false, accumulatedDeltaSeconds: 30)
      ).id)
    _ = try liveStore.transition(operationId: operationID, to: .sending)

    let environment = Self.environment(hardware: hardware, mode: .runtime, database: database)

    let state = try database.read { db in try OutboxOperationRecord.fetchOne(db, key: operationID)?.state }
    #expect(state == .sending)
    withExtendedLifetime(environment) {}
  }

  /// Removal gets the live graph's drain, so unsent progress has one bounded send before the
  /// outbox is deleted with the account.
  @Test("runtime removal is given an outbox drain")
  func runtimeRemovalIsGivenAnOutboxDrain() async throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let database = try AppDatabase.inMemory()
    _ = try AccountDAO(database: database).save(
      AccountRecord(
        clientUUID: "removal-outbox-composition",
        serverBaseURL: "https://removal-outbox-composition.invalid",
        serverUserId: "removal-outbox-user",
        serverVersion: "2.35.1",
        defaultLibraryId: "removal-outbox-library"))
    let environment = Self.environment(hardware: hardware, mode: .runtime, database: database)
    let service = try #require(environment.dependencies.account as? AccountLifecycleService)
    let removalCoordinatorChild = try #require(
      Mirror(reflecting: service).children.first(where: { $0.label == "removalCoordinator" })?.value)
    let removalCoordinator = try #require(
      Mirror(reflecting: removalCoordinatorChild).children.first?.value as? AccountRemovalCoordinator)
    let drain = try #require(
      Mirror(reflecting: removalCoordinator).children
        .first { $0.label == "drainOutboxBeforeRemoval" }?.value
        as? @concurrent @Sendable () async -> Void)

    // An empty outbox: the shared drain returns without sending anything.
    await drain()
  }

  /// Removal reuses the runtime graph's live playback and transfer engine rather than composing
  /// its own.
  @Test("runtime removal reuses the live playback and download coordinator")
  func runtimeRemovalReusesTheLiveGraph() async throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let database = try AppDatabase.inMemory()
    _ = try AccountDAO(database: database).save(
      AccountRecord(
        clientUUID: "removal-live-graph",
        serverBaseURL: "https://removal-live-graph.invalid",
        serverUserId: "removal-live-graph-user",
        serverVersion: "2.35.1",
        defaultLibraryId: "removal-live-graph-library"))
    let environment = Self.environment(hardware: hardware, mode: .runtime, database: database)
    let coordinator = try Self.removalCoordinator(in: environment)

    let downloadCoordinator = try #require(handDownloadCoordinator(environment))
    let download = try Self.liveCollaborator(named: "downloadCoordinator", of: coordinator)
    #expect(try #require(download as? DownloadCoordinator) === downloadCoordinator)

    let playback = try Self.liveCollaborator(named: "playback", of: coordinator)
    #expect(playback is StreamConfiguringPlaybackSyncing)
  }

  /// The removal-only graph has no live playback, transfer engine, sync shutdown or drain. The
  /// coordinator's optional collaborators are how that absence is observable.
  @Test("pending removal composes the coordinator with no live collaborators")
  func pendingRemovalCoordinatorHasNoLiveGraph() throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let database = try AppDatabase.inMemory()
    let journal = AccountRemovalJournalStore(database: database)
    try journal.clear()
    defer { try? journal.clear() }
    try journal.create(
      AccountRemovalJournalRecord(
        serverBaseURL: "https://pending-live-graph.invalid",
        serverUserId: "pending-live-graph-user",
        accountRowId: 1,
        downloadsRootRelativePath: "Downloads",
        createdAt: Date()))

    let environment = Self.environment(
      hardware: hardware, mode: .automatic, database: database)
    let coordinator = try Self.removalCoordinator(in: environment)

    // `Optional`'s `Mirror` reflects `nil` as no children and `.some(x)` as one.
    for label in ["playback", "downloadCoordinator"] {
      let child = try #require(
        Mirror(reflecting: coordinator).children.first { $0.label == label }?.value)
      #expect(Mirror(reflecting: child).children.isEmpty, "\(label) must stay inert")
    }
  }

  /// An endpoint switch rebuilds without any removal, so the old sync graph must still shut down
  /// first.
  @Test("retiring an environment shuts down its sync engine; a setup environment has none")
  func retiringAnEnvironmentShutsDownItsSyncEngine() async throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let database = try AppDatabase.inMemory()
    _ = try AccountDAO(database: database).save(
      AccountRecord(
        clientUUID: "retire-sync-composition",
        serverBaseURL: "https://retire-sync-composition.invalid",
        serverUserId: "retire-sync-user",
        serverVersion: "2.35.1",
        defaultLibraryId: "retire-sync-library"))
    let environment = Self.environment(hardware: hardware, mode: .runtime, database: database)
    let engine = try #require(environment.dependencies.sync as? SyncEngine)
    #expect(Self.isShutDown(engine) == false)

    let shutdown = try #require(environment.shutDownSync())
    await shutdown.value

    #expect(Self.isShutDown(engine) == true)
    #expect(Self.environment(hardware: hardware, mode: .automatic).shutDownSync() == nil)
  }

  // MARK: - Podcast auto-download composition

  @Test("runtime composition wires the real PodcastSettingsStore, not the NoOp defaults")
  func podcastSettingsDependenciesAreRealConformances() throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let database = try AppDatabase.inMemory()
    _ = try AccountDAO(database: database).save(
      AccountRecord(
        clientUUID: "podcast-settings-composition",
        serverBaseURL: "https://podcast-settings-composition.invalid",
        serverUserId: "podcast-settings-user",
        serverVersion: "2.35.1",
        defaultLibraryId: "podcast-settings-library"))
    let environment = Self.environment(
      hardware: hardware, mode: .runtime, database: database)

    #expect(environment.dependencies.podcastSettingsReading is PodcastSettingsStore)
    #expect(environment.dependencies.podcastSettingsWriting is PodcastSettingsStore)
    #expect((environment.dependencies.podcastSettingsReading is NoOpPodcastSettingsAccess) == false)
  }

  // MARK: - Podcast show ordering composition

  @Test("runtime composition wires the account-scoped DefaultPodcastShowOrdering, not the NoOp default")
  func podcastShowOrderingIsRealAccountScopedConformance() throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let database = try AppDatabase.inMemory()
    let account = try AccountDAO(database: database).save(
      AccountRecord(
        clientUUID: "show-ordering-composition",
        serverBaseURL: "https://show-ordering-composition.invalid",
        serverUserId: "show-ordering-user",
        serverVersion: "2.35.1",
        defaultLibraryId: "show-ordering-library"))
    let environment = Self.environment(hardware: hardware, mode: .runtime, database: database)

    let ordering = environment.dependencies.podcastShowOrdering
    #expect(ordering is DefaultPodcastShowOrdering)
    #expect((ordering is NoOpPodcastShowOrdering) == false)
    // Scoped to this account. Order rows are account-owned, so a store built against the wrong id
    // would silently show another account's arrangement.
    let scopedAccountId = try #require(
      Mirror(reflecting: ordering).children.first(where: { $0.label == "accountId" })?.value as? Int64)
    #expect(scopedAccountId == account.id)
  }

  @Test("an unauthenticated launch keeps no-op ordering and opens no account-owned show observation")
  func setupOnlyCompositionLeavesShowOrderingInert() async {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let environment = Self.environment(hardware: hardware, mode: .automatic)

    #expect(environment.composition == .setup)
    #expect(environment.dependencies.podcastShowOrdering is NoOpPodcastShowOrdering)
    // No account exists before login, so the setup graph must not open a `ValueObservation` over
    // the account-owned order tables. The no-op's stream finishes immediately rather than emitting
    // a fabricated snapshot.
    var iterator = environment.dependencies.podcastShowOrdering.observeShows().makeAsyncIterator()
    #expect(await iterator.next() == nil)
  }

  @Test("an unauthenticated launch never constructs the account-scoped auto-download observations")
  func setupOnlyCompositionLeavesAutoDownloadInert() {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let environment = Self.environment(hardware: hardware, mode: .automatic)

    #expect(environment.composition == .setup)
    // The setup graph's `AppDependencies` init (`AppEnvironment.swift`) supplies none of
    // `podcastSettingsReading`, `podcastSettingsWriting` or `downloadIntents`. Each stays at its
    // `NoOp` default, which proves this path never reaches `PodcastSettingsStore` or
    // `PodcastBackgroundRefreshHardware.sharedServices`, the call that would construct the
    // account-scoped auto-download coordinator and reaper.
    #expect(environment.dependencies.podcastSettingsReading is NoOpPodcastSettingsAccess)
    #expect(environment.dependencies.podcastSettingsWriting is NoOpPodcastSettingsAccess)
    #expect(environment.dependencies.downloadIntents is NoOpDownloadIntents)
  }

  @Test(
    "a same-process background wake resolves the identical shared services, including connectivity"
  )
  func runtimeCompositionSharesDownloadAndAutoDownloadInstancesWithBackgroundWake() async throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let database = try AppDatabase.inMemory()
    let account = try AccountDAO(database: database).save(
      AccountRecord(
        clientUUID: "bg-share-client",
        serverBaseURL: "https://bg-share-composition.invalid",
        serverUserId: "bg-share-user",
        serverVersion: "2.35.1",
        defaultLibraryId: "bg-share-library"))
    let accountId = try #require(account.id)

    // Mirrors `RootView`'s single construction point: an `AppEnvironment` is already alive, and the
    // background wake shares this process.
    let environment = Self.environment(hardware: hardware, mode: .runtime, database: database)
    guard let downloadCoordinator = handDownloadCoordinator(environment)
    else {
      Issue.record("expected the production DownloadCoordinator conformance")
      return
    }

    // Simulates `PodcastBackgroundRefreshHardware.handle()` resolving the same server and account
    // key `AppEnvironment.init` used, which is a cache hit. Every field below is the identical
    // instance `environment` already uses internally (the SyncEngine trigger, `podcastShowRefresh`,
    // the `PlaybackSessionCoordinator` reap closure), not a second competing construction.
    let server = try ABSServerConfig(
      url: try #require(URL(string: "https://bg-share-composition.invalid")))
    let services = PodcastBackgroundRefreshHardware.sharedServices(
      key: AppEnvironment.sharedServicesKey(server: server, accountID: accountId),
      audiobookshelf: PodcastBackgroundRefreshHardware.AudiobookshelfInputs(
        server: server,
        tokenAccount: try account.credentialTokenAccount,
        tokenStore: try KeychainTokenStore(),
        customHeaderStore: InMemoryCustomHeaderStore(),
        accountId: accountId,
        clearCachedArtwork: {}),
      feedCredentialStore: InMemoryFeedCredentialStore(),
      database: database,
      diagnostics: DiagnosticsStore(database: database),
      accountLifecycle: AccountLifecycleService(
        tokenStore: try KeychainTokenStore(), accountDAO: AccountDAO(database: database),
        accountEndpointDAO: AccountEndpointDAO(database: database),
        accountRemover: AccountRemover(database: database)),
      appLifecycle: environment.dependencies.appLifecycle,
      networkConditions: NetworkConditionsReducer(path: RealPathObserving(), power: RealPowerObserving()),
      podcastSettingsReading: PodcastSettingsStore(database: database, accountId: accountId),
      nativePodcastSubscriptions: NoOpNativePodcastSubscriptionsReading(),
      notificationIntent: DisabledRSSNotificationIntent(),
      notificationScheduler: NoOpRSSLocalNotificationScheduler())

    let audiobookshelf = try #require(services.audiobookshelf)
    #expect(services.accountFree.downloadCoordinator === downloadCoordinator)
    #expect(audiobookshelf.podcastAutoDownload != nil)
    #expect(audiobookshelf.podcastAutoDownloadReaper != nil)
    let connectivityModel = try #require(environment.connectivityModel)
    #expect(audiobookshelf.connectivityModel === connectivityModel)

    // The observer passed to `ABSClient.production` is kept in this bundle for inspection. Its
    // forwarding path must reach the cached monitor the model projects. A second monitor would
    // leave this state at `.unknown`.
    await audiobookshelf.serverReachabilityObserver.reachabilityEvent(.responded)
    #expect(audiobookshelf.serverReachabilityMonitor.current == .reachable)

    // The monitor gates recovery probing on the foreground, and this bundle outlives every
    // `AppEnvironment` rebuilt over it. The scene adapter it was built with must be the one
    // `RootView` keeps driving, not a per-environment copy that goes silent after the first rebuild
    // or background wake.
    #expect(environment.dependencies.appLifecycle as AnyObject === AppEnvironment.sharedLifecycle)
  }

  @Test("a background-session or overnight-analysis wake joins the live environment's coordinator")
  func backgroundServicesResolveTheEnvironmentsDownloadCoordinator() async throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let database = try AppDatabase.inMemory()
    let account = try AccountDAO(database: database).save(
      AccountRecord(
        clientUUID: "bg-entry-client",
        serverBaseURL: "https://bg-entry-composition.invalid",
        serverUserId: "bg-entry-user",
        serverVersion: "2.35.1",
        defaultLibraryId: "bg-entry-library"))
    let environment = Self.environment(hardware: hardware, mode: .runtime, database: database)
    let downloadCoordinator = try #require(
      handDownloadCoordinator(environment))

    // Built by hand rather than through `backgroundAccount()`, whose custom-header read fails in
    // the unsigned test host (`errSecMissingEntitlement`). The test covers the shared-cache join.
    let resolved = PodcastBackgroundRefreshHardware.BackgroundAccount(
      database: database, accountId: try #require(account.id),
      tokenAccount: try account.credentialTokenAccount,
      server: try ABSServerConfig(url: try #require(URL(string: account.serverBaseURL))),
      tokenStore: try KeychainTokenStore(), customHeaderStore: try KeychainCustomHeaderStore(),
      feedCredentialStore: try KeychainFeedCredentialStore())
    let services = PodcastBackgroundRefreshHardware.services(
      for: resolved,
      networkConditions: NetworkConditionsReducer(path: RealPathObserving(), power: RealPowerObserving()))

    #expect(services.accountFree.downloadCoordinator === downloadCoordinator)
  }

  @Test("a background entry with no account composes nothing")
  func backgroundServicesWithoutAnAccountComposeNothing() throws {
    let database = try AppDatabase.inMemory()

    #expect(
      PodcastBackgroundRefreshHardware.backgroundServices(
        database: database, podcastsOnlyModeEnabled: false) == nil)
  }

  @Test(
    "the cold-launch-safe background composition alone (no AppEnvironment) resolves a working auto-download coordinator/reaper and nothing beyond client/downloads/show-refresh"
  )
  func coldBackgroundLaunchStartsTheAutoDownloadPassAndNothingElse() throws {
    let database = try AppDatabase.inMemory()
    let account = try AccountDAO(database: database).save(
      AccountRecord(
        clientUUID: "cold-launch-client",
        serverBaseURL: "https://cold-launch-composition.invalid",
        serverUserId: "cold-launch-user",
        serverVersion: "2.35.1",
        defaultLibraryId: "cold-launch-library"))
    let accountId = try #require(account.id)
    let server = try ABSServerConfig(
      url: try #require(URL(string: "https://cold-launch-composition.invalid")))
    let key = AppEnvironment.sharedServicesKey(server: server, accountID: accountId)

    // Constructs no `AppEnvironment` or `RootComposition`. This mirrors
    // `PodcastBackgroundRefreshHardware.handle()`, which does not build an `AppEnvironment` and so
    // has no playback session recovery or item-progress coordinator.
    let appLifecycle = ScenePhaseAppLifecycle(
      backgroundTaskProviding: FakeBackgroundTaskProviding())
    func resolve() throws -> PodcastBackgroundRefreshHardware.SharedServices {
      PodcastBackgroundRefreshHardware.sharedServices(
        key: key,
        audiobookshelf: PodcastBackgroundRefreshHardware.AudiobookshelfInputs(
          server: server,
          tokenAccount: try account.credentialTokenAccount,
          tokenStore: try KeychainTokenStore(),
          customHeaderStore: InMemoryCustomHeaderStore(),
          accountId: accountId,
          clearCachedArtwork: {}),
        feedCredentialStore: InMemoryFeedCredentialStore(),
        database: database,
        diagnostics: DiagnosticsStore(database: database),
        accountLifecycle: AccountLifecycleService(
          tokenStore: try KeychainTokenStore(), accountDAO: AccountDAO(database: database),
          accountEndpointDAO: AccountEndpointDAO(database: database),
          accountRemover: AccountRemover(database: database)),
        appLifecycle: appLifecycle,
        networkConditions: NetworkConditionsReducer(
          path: RealPathObserving(), power: RealPowerObserving()),
        podcastSettingsReading: PodcastSettingsStore(database: database, accountId: accountId),
        nativePodcastSubscriptions: NoOpNativePodcastSubscriptionsReading(),
        notificationIntent: DisabledRSSNotificationIntent(),
        notificationScheduler: NoOpRSSLocalNotificationScheduler(),
        applicationSupportDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(
          "whirr-cold-launch-\(UUID().uuidString)", isDirectory: true))
    }

    let services = try resolve()
    #expect(services.audiobookshelf?.podcastAutoDownload != nil)
    #expect(services.audiobookshelf?.podcastAutoDownloadReaper != nil)

    // A second, overlapping cold wake under the same key never builds a competing
    // `DownloadCoordinator`. It joins the one already cached.
    let again = try resolve()
    #expect(again.accountFree.downloadCoordinator === services.accountFree.downloadCoordinator)
    #expect(again.audiobookshelf?.podcastAutoDownload === services.audiobookshelf?.podcastAutoDownload)
  }

  // MARK: - Account-free shared services

  /// The bundle a launch with no server composes: no Audiobookshelf half at all, but a real
  /// download coordinator and the device-owned automatic-download pass and reaper.
  @Test("the account-free bundle builds with no server and vends the RSS automation")
  func accountFreeBundleBuildsWithoutAudiobookshelf() throws {
    // The cache is one process-wide slot; the App lane runs serially in one process.
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let database = try AppDatabase.inMemory()
    let defaults = try #require(UserDefaults(suiteName: "podcasts-only-\(UUID().uuidString)"))
    let tokenStore = try KeychainTokenStore()
    let accountLifecycle = AccountLifecycleService(
      tokenStore: tokenStore, accountDAO: AccountDAO(database: database),
      accountEndpointDAO: AccountEndpointDAO(database: database),
      accountRemover: AccountRemover(database: database))
    let appLifecycle = ScenePhaseAppLifecycle(backgroundTaskProviding: FakeBackgroundTaskProviding())
    func resolve() -> PodcastBackgroundRefreshHardware.SharedServices {
      PodcastBackgroundRefreshHardware.sharedServices(
        key: PodcastBackgroundRefreshHardware.podcastsOnlyKey,
        audiobookshelf: nil,
        feedCredentialStore: InMemoryFeedCredentialStore(),
        database: database,
        diagnostics: DiagnosticsStore(database: database),
        accountLifecycle: accountLifecycle,
        appLifecycle: appLifecycle,
        networkConditions: NetworkConditionsReducer(
          path: RealPathObserving(), power: RealPowerObserving()),
        podcastSettingsReading: NativePodcastSettingsStore(database: database),
        nativePodcastSubscriptions: NativePodcastSubscriptionsPreference(defaults: defaults),
        notificationIntent: PodcastNotificationPreference(defaults: defaults),
        notificationScheduler: NoOpRSSLocalNotificationScheduler(),
        applicationSupportDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(
          "whirr-podcasts-only-\(UUID().uuidString)", isDirectory: true))
    }

    let services = resolve()
    #expect(services.audiobookshelf == nil)
    // The coordinator, the RSS pass and its reaper are non-optional members, so their existence is
    // the type system's guarantee; a second resolve proves they are the cached instances rather
    // than a competing construction.
    let again = resolve()
    #expect(again.accountFree.downloadCoordinator === services.accountFree.downloadCoordinator)
    #expect(
      again.accountFree.rssPodcastAutoDownload === services.accountFree.rssPodcastAutoDownload)
    #expect(
      again.accountFree.rssPodcastAutoDownloadReaper
        === services.accountFree.rssPodcastAutoDownloadReaper)
  }

  /// A connected bundle whose account row has not resolved still builds the device-owned pass, but
  /// never the server-owned one.
  @Test("a connected bundle with no account id builds the RSS automation only")
  func connectedBundleWithoutAnAccountBuildsTheRSSAutomation() throws {
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let database = try AppDatabase.inMemory()
    let defaults = try #require(UserDefaults(suiteName: "no-account-\(UUID().uuidString)"))
    let server = try ABSServerConfig(
      url: try #require(URL(string: "https://connected-no-account.invalid")))
    let key = "connected-no-account-\(UUID().uuidString)"
    func resolve() throws -> PodcastBackgroundRefreshHardware.SharedServices {
      PodcastBackgroundRefreshHardware.sharedServices(
        key: key,
        audiobookshelf: PodcastBackgroundRefreshHardware.AudiobookshelfInputs(
          server: server,
          tokenAccount: nil,
          tokenStore: try KeychainTokenStore(),
          customHeaderStore: InMemoryCustomHeaderStore(),
          accountId: nil,
          clearCachedArtwork: {}),
        feedCredentialStore: InMemoryFeedCredentialStore(),
        database: database,
        diagnostics: DiagnosticsStore(database: database),
        accountLifecycle: AccountLifecycleService(
          tokenStore: try KeychainTokenStore(), accountDAO: AccountDAO(database: database),
          accountEndpointDAO: AccountEndpointDAO(database: database),
          accountRemover: AccountRemover(database: database)),
        appLifecycle: ScenePhaseAppLifecycle(backgroundTaskProviding: FakeBackgroundTaskProviding()),
        networkConditions: NetworkConditionsReducer(
          path: RealPathObserving(), power: RealPowerObserving()),
        podcastSettingsReading: NativePodcastSettingsStore(database: database),
        nativePodcastSubscriptions: NativePodcastSubscriptionsPreference(defaults: defaults),
        notificationIntent: PodcastNotificationPreference(defaults: defaults),
        notificationScheduler: NoOpRSSLocalNotificationScheduler())
    }

    let services = try resolve()
    let audiobookshelf = try #require(services.audiobookshelf)
    #expect(audiobookshelf.podcastAutoDownload == nil)
    #expect(audiobookshelf.podcastAutoDownloadReaper == nil)
    // The server-save seams stay inert with no account id.
    #expect(audiobookshelf.nativeEpisodeServerSaving is NoOpNativeEpisodeServerSaving)
    #expect(
      audiobookshelf.serverPodcastAutomationSettingsWriting
        is NoOpServerPodcastAutomationSettingsWriting)
    // The RSS pass and reaper are non-optional members of the account-free bundle, so this graph
    // always has them; a second resolve proves they are the cached instances.
    let again = try resolve()
    #expect(
      again.accountFree.rssPodcastAutoDownload === services.accountFree.rssPodcastAutoDownload)
    #expect(
      again.accountFree.rssPodcastAutoDownloadReaper
        === services.accountFree.rssPodcastAutoDownloadReaper)
  }

  // MARK: - Playback origin routing

  @Test("runtime composition routes playback between server and device-owned coordinators")
  func playbackSyncingRoutesByOrigin() throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let database = try AppDatabase.inMemory()
    _ = try AccountDAO(database: database).save(
      AccountRecord(
        clientUUID: "playback-routing-composition",
        serverBaseURL: "https://playback-routing.invalid",
        serverUserId: "playback-user",
        serverVersion: "2.35.1",
        defaultLibraryId: "playback-library"))
    let environment = Self.environment(
      hardware: hardware, mode: .runtime, database: database)

    #expect(environment.dependencies.playbackSync is StreamConfiguringPlaybackSyncing)
    let routed = try #require(
      Mirror(reflecting: environment.dependencies.playbackSync).children
        .first(where: { $0.label == "underlying" })?.value)
    #expect(routed is RoutingPlaybackSyncing)

    let legs = Mirror(reflecting: routed).children
    let backend = try #require(
      legs.first { $0.label == "accountBackend" }?.value as? PlaybackSessionCoordinator)
    #expect(backend === environment.runtimePlayback?.accountCoordinator)
    #expect(legs.first { $0.label == "rssSyncing" }?.value is RSSPlaybackCoordinator)
  }

  @Test("the playback composition's run model uses the environment's SmartListServices")
  func playbackRunModelUsesTheEnvironmentSmartListServices() throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let environment = Self.environment(
      hardware: hardware, mode: .runtime, database: try Self.authenticatedDatabase())

    // Only the full instance the environment builds supplies the run observation and the save-time
    // expansion; a bare `SmartListServices(database:subscriptions:accountIdentity:)` leaves them
    // at their no-op defaults.
    let services = try #require(environment.smartListServices)
    #expect(services.observeActiveRunListID != nil)

    // `@Observable` stores the property as `_services`; read either spelling so the assertion is
    // about the wiring, not the macro's storage detail.
    let runModel = try #require(environment.dependencies.smartListRun)
    let storedServices = Mirror(reflecting: runModel).children
      .first { $0.label == "services" || $0.label == "_services" }?.value
    let runServices = try #require(storedServices as? SmartListServices)
    #expect(runServices.observeActiveRunListID != nil)
  }

  /// Finishing a device-owned episode must reap device-owned auto-downloads. The account-owned
  /// reaper only sees server rows, so wiring it here would leave RSS retention to the next feed
  /// refresh.
  @Test("finishing an RSS episode reaps RSS auto-downloads")
  func rssPlaybackFinishReapsRSSAutoDownloads() async throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let database = try AppDatabase.inMemory()
    _ = try AccountDAO(database: database).save(
      AccountRecord(
        clientUUID: "rss-finish-reap",
        serverBaseURL: "https://rss-finish-reap.invalid",
        serverUserId: "rss-finish-reap-user",
        serverVersion: "2.35.1",
        defaultLibraryId: "rss-finish-reap-library"))
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "whirr-composition-\(UUID().uuidString)", isDirectory: true)
    let environment = Self.environment(
      hardware: hardware, mode: .runtime, database: database,
      applicationSupportDirectory: directory)

    try await NativePodcastSettingsStore(database: database).setGlobalDeleteAfterPlayed(true)
    let feedID = try await RSSFeedStore(database: database).subscribe(
      feedURL: try #require(URL(string: "https://feeds.invalid/finish-reap.xml")), title: "Show",
      author: nil, synopsis: nil, artworkURL: nil, subscribedAt: Date(timeIntervalSince1970: 1))
    _ = try await RSSEpisodeStore(database: database).applyRefresh(
      feedId: feedID,
      episodes: [
        RSSEpisodeUpsert(
          identityKey: "finished", guid: "finished", title: "Finished",
          enclosureURL: try #require(URL(string: "https://cdn.invalid/finished.mp3")),
          enclosureType: "audio/mpeg", declaredBytes: 100,
          publishedAt: Date(timeIntervalSince1970: 100), durationSeconds: 60)
      ])
    let episodeID = try #require(
      try await database.readAsync { db in
        try Int64.fetchOne(db, sql: "SELECT id FROM rssEpisode WHERE feedId = ?", arguments: [feedID])
      })
    let downloads = try RSSDownloadStore(database: database)
    let claimed = try downloads.claimOrCreate(
      episodeId: episodeID, origin: .automatic, decidedStamp: Date(timeIntervalSince1970: 500))
    let downloadID = try #require(claimed.id)
    // A completed row needs its file. The launch integrity sweep demotes a completed row without
    // one to failed, and the reaper only claims completed rows.
    let file = directory.appendingPathComponent("Downloads", isDirectory: true)
      .appendingPathComponent(claimed.relativePath)
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(count: 100).write(to: file)
    _ = try downloads.transition(downloadId: downloadID, to: .downloading)
    _ = try downloads.complete(downloadId: downloadID, actualBytes: 100)
    _ = try await RSSEpisodeStateStore(database: database).recordTick(
      episodeId: episodeID, position: 60, finished: true, capturedSequence: 0,
      now: Date(timeIntervalSince1970: 600))
    // Composition starts the launch integrity sweep detached, so under load it can land after the
    // seeding above. Running it here makes that ordering the only one this test sees.
    let downloadCoordinator = try #require(
      handDownloadCoordinator(environment))
    await downloadCoordinator.reconcileAfterLaunch()

    let routed = try #require(
      Mirror(reflecting: environment.dependencies.playbackSync).children
        .first(where: { $0.label == "underlying" })?.value)
    let rssCoordinator = try #require(
      Mirror(reflecting: routed).children.first { $0.label == "rssSyncing" }?.value
        as? RSSPlaybackCoordinator)
    let reap = try #require(
      Mirror(reflecting: rssCoordinator).children
        .first { $0.label == "requestPodcastAutoDownloadReap" }?.value
        // Core's closure type. This target's approachable concurrency would otherwise spell it
        // `nonisolated(nonsending)` and fail to match.
        as? @concurrent @Sendable () async -> Void)

    await reap()

    #expect(try downloads.fetch(episodeId: episodeID) == nil)
    #expect(FileManager.default.fileExists(atPath: file.path) == false)
  }

  // MARK: - Search

  @Test("runtime composition wires the real cross-library search, recents, and author/series reading")
  func searchDependenciesAreRealConformances() throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let database = try AppDatabase.inMemory()
    _ = try AccountDAO(database: database).save(
      AccountRecord(
        clientUUID: "search-composition",
        serverBaseURL: "https://search-composition.invalid",
        serverUserId: "search-user",
        serverVersion: "2.35.1",
        defaultLibraryId: "search-library"))
    let environment = Self.environment(
      hardware: hardware, mode: .runtime, database: database)

    #expect(environment.dependencies.searchReading is DefaultSearchReading)
    #expect(environment.dependencies.recentSearchStore is RecentSearchStore)
    #expect(environment.dependencies.authorSeriesReading is AuthorSeriesService)
    #expect((environment.dependencies.searchReading is NoOpSearchReading) == false)
    #expect((environment.dependencies.recentSearchStore is NoOpRecentSearchStoring) == false)
    #expect((environment.dependencies.authorSeriesReading is NoOpAuthorSeriesReading) == false)
  }

  @Test("rebuilding AppEnvironment never creates a second background-download session/adapter")
  func appEnvironmentRebuildReusesSharedBackgroundDownloadAdapter() {
    // Touch the adapter first, as either wake route does in production, before any `AppEnvironment`
    // exists. This proves construction never replaces it.
    let adapterBefore = ObjectIdentifier(BackgroundDownloadHardware.adapter)
    let sessionIdentifierBefore = BackgroundDownloadHardware.adapter.sessionIdentifier

    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let first = Self.environment(hardware: hardware)
    let second = Self.environment(hardware: hardware)

    #expect(ObjectIdentifier(BackgroundDownloadHardware.adapter) == adapterBefore)
    #expect(BackgroundDownloadHardware.adapter.sessionIdentifier == sessionIdentifierBefore)
    #expect(handDownloadCoordinator(first) != nil)
    #expect(handDownloadCoordinator(second) != nil)
  }

  @Test("a rebuilt environment becomes foreground when seeded with the current scene phase")
  func rebuiltEnvironmentCanBeSeededFromCurrentScenePhase() throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let database = try AppDatabase.inMemory()
    let environment = Self.environment(
      hardware: hardware, mode: .runtime, database: database)

    // Seed the starting state rather than assume it. The lifecycle is one object per process,
    // shared by every rebuilt environment, so whether it is foreground here depends on what ran
    // earlier. The test checks that a rebuilt environment picks up the phase, not what it
    // inherited.
    environment.handleScenePhase(.background)
    #expect(environment.dependencies.appLifecycle.isForeground == false)

    environment.handleScenePhase(.active)

    #expect(environment.dependencies.appLifecycle.isForeground)
  }

  /// One per process, threaded through every rebuild, as `PlaybackHardware` does.
  /// `RootView.rebuildAfterAuthentication` runs on the main thread the instant login succeeds. A
  /// per-environment `AppDatabase` would open a second `DatabasePool` on the same file, re-run
  /// migrations, and contend with the outgoing environment's open pool (`busyMode = .timeout(5)`
  /// blocks rather than failing fast) in the first-launch window.
  @Test("every environment rebuild shares the process's one database rather than opening a second pool")
  func environmentRebuildSharesOneDatabase() throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let database = try AppDatabase.inMemory()
    let first = Self.environment(
      hardware: hardware, mode: .automatic, database: database)
    let second = Self.environment(
      hardware: hardware, mode: .runtime, database: database)

    let firstDatabase = try #require(
      Mirror(reflecting: first).children.first(where: { $0.label == "database" })?.value as? AppDatabase)
    let secondDatabase = try #require(
      Mirror(reflecting: second).children.first(where: { $0.label == "database" })?.value as? AppDatabase)

    #expect(firstDatabase === secondDatabase)
  }

  @Test(
    "AccountLifecycleService composes a real, non-nil AccountRemovalCoordinator so logout resolves to the full removal sequence"
  )
  func accountLifecycleComposesRemovalCoordinator() throws {
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let environment = Self.environment(hardware: hardware)

    guard let service = environment.dependencies.account as? AccountLifecycleService else {
      Issue.record("expected the production AccountLifecycleService conformance")
      return
    }

    guard
      let removalCoordinatorChild = Mirror(reflecting: service).children.first(where: {
        $0.label == "removalCoordinator"
      })
    else {
      Issue.record("AccountLifecycleService no longer stores a removalCoordinator property")
      return
    }

    // `Optional`'s `Mirror` reflects `.some(x)` as one child and `nil` as none. This separates the
    // composed `AccountRemovalCoordinator` from the older default (`removalCoordinator: nil`),
    // which sent `logout()` down the inline database-only path instead of the full removal
    // sequence.
    #expect(Mirror(reflecting: removalCoordinatorChild.value).children.count == 1)
  }

  /// The proxy-header Keychain read can fail while the account row is readable
  /// (`AfterFirstUnlockThisDeviceOnly` before first unlock; `errSecMissingEntitlement` on an
  /// unsigned host). That must cost only the headers: demoting to the unconfigured literal would
  /// point the client, artwork scope and downloads at the wrong server, key `sharedServices` on
  /// it, and let a later rebuild compose a second `DownloadCoordinator`.
  @Test("an unreadable header Keychain costs the headers, not the account's own server")
  func headerStoreFailureKeepsTheAccountServer() {
    let account = AccountRecord(
      clientUUID: "header-store-failure",
      serverBaseURL: "https://header-store-failure.invalid",
      serverUserId: "header-store-failure-user",
      serverVersion: "2.35.1",
      defaultLibraryId: "header-store-failure-library")

    let config = AppEnvironment.serverConfig(
      for: account, factory: ABSServerConfigFactory(customHeaderStore: FailingCustomHeaderStore()))

    #expect(config.baseURL.absoluteString == "https://header-store-failure.invalid")
    #expect(config.customHeaders == .none)
  }

  /// Every downloads-root site — the ABS and RSS file stores, account removal and ad-skip's
  /// local-episode reader — must derive the same root from the same injected Application Support
  /// directory.
  @Test("ad-skip's episode reader resolves the shared downloads root from the injected seam")
  func adSkipReaderUsesTheInjectedApplicationSupportDirectory() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "whirr-downloads-root-\(UUID().uuidString)", isDirectory: true)
    let database = try AppDatabase.inMemory()

    let reader = AdSkipComposition.makeLocalEpisodeReader(
      database: database, applicationSupportDirectory: directory)

    #expect(
      reader.downloadsRootURL == DownloadLocations.root(applicationSupportDirectory: directory))
    #expect(
      reader.downloadsRootURL == directory.appendingPathComponent("Downloads", isDirectory: true))
  }

  private static func removalCoordinator(
    in environment: AppEnvironment
  ) throws -> AccountRemovalCoordinator {
    let service = try #require(environment.dependencies.account as? AccountLifecycleService)
    // An `Optional` reflects `.some(x)` as one child holding `x`.
    let stored = try #require(
      Mirror(reflecting: service).children.first(where: { $0.label == "removalCoordinator" })?.value)
    return try #require(Mirror(reflecting: stored).children.first?.value as? AccountRemovalCoordinator)
  }

  /// One of the coordinator's stored optional collaborators, unwrapped out of its `Optional`.
  private static func liveCollaborator(
    named label: String, of coordinator: AccountRemovalCoordinator
  ) throws -> Any {
    let child = try #require(
      Mirror(reflecting: coordinator).children.first { $0.label == label }?.value)
    return try #require(Mirror(reflecting: child).children.first?.value)
  }

  /// `SyncEngine` exposes no shutdown state, so the stored flag is read once the engine is
  /// quiescent.
  private static func isShutDown(_ engine: SyncEngine) -> Bool? {
    Mirror(reflecting: engine).children.first { $0.label == "isShutdown" }?.value as? Bool
  }

  private static func authenticatedDatabase() throws -> AppDatabase {
    let database = try AppDatabase.inMemory()
    _ = try AccountDAO(database: database).save(
      AccountRecord(
        clientUUID: "app-environment-composition",
        serverBaseURL: "https://app-environment-composition.invalid",
        serverUserId: "app-environment-composition-user",
        serverVersion: "2.35.1",
        defaultLibraryId: "app-environment-composition-library"))
    return database
  }

  private static func environment(
    hardware: PlaybackHardware,
    mode: AppEnvironment.Mode = .runtime,
    database: AppDatabase? = nil,
    accountState: AccountLaunchState? = nil,
    applicationSupportDirectory: URL? = nil,
    defaults: UserDefaults = .standard
  ) -> AppEnvironment {
    let database = database ?? (try! AppDatabase.inMemory())
    let directory =
      applicationSupportDirectory
      ?? FileManager.default.temporaryDirectory.appendingPathComponent(
        "whirr-composition-\(UUID().uuidString)", isDirectory: true)
    return AppEnvironment(
      hardware: hardware,
      mode: mode,
      database: database,
      accountState: accountState,
      applicationSupportDirectory: directory,
      defaults: defaults)
  }

  private static func podcastsOnlyEnvironment(defaults: UserDefaults = .standard) -> AppEnvironment {
    Self.environment(
      hardware: PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering()),
      mode: .automatic,
      accountState: AccountLaunchState(
        account: nil, removalIsPending: false, podcastsOnlyModeEnabled: true),
      defaults: defaults)
  }
}

/// Test double for `CustomHeaderStoring` whose reads fail the way `KeychainCustomHeaderStore`'s do
/// when the item is unreadable (locked before first unlock, or an unsigned host).
/// `AppEnvironment.serverConfig(for:factory:)` must survive that without losing the account's
/// server.
private struct FailingCustomHeaderStore: CustomHeaderStoring {
  struct Failure: Error {}

  func save(_ headers: CustomHeaders, for serverURL: URL) throws { throw Failure() }
  func load(for serverURL: URL) throws -> CustomHeaders? { throw Failure() }
  func clear(for serverURL: URL) throws { throw Failure() }
}

/// The coordinator behind the app's download intents. With an account they are the Up Next
/// declining wrapper over the smart-list one over the pinned-list one; without one, the smart-list
/// wrapper alone. Innermost, the playback-closing wrapper sits over the coordinator. So a hand
/// removal is recorded before it reaches the coordinator.
@MainActor
func handDownloadCoordinator(_ environment: AppEnvironment) -> DownloadCoordinator? {
  var intents = environment.dependencies.downloadIntents
  if let upNext = intents as? UpNextDecliningDownloadIntents { intents = upNext.wrapped }
  if let smart = intents as? SmartListDecliningDownloadIntents { intents = smart.wrapped }
  if let pinned = intents as? PinnedListDecliningDownloadIntents { intents = pinned.wrapped }
  if let closing = intents as? PlaybackClosingDownloadIntents { intents = closing.wrapped }
  return intents as? DownloadCoordinator
}
