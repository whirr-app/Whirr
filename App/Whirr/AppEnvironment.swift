import ABSApi
import AppModel
import DesignSystem
import Foundation
import Persistence
import PlayerCore
import PodcastFeeds
import ReaderCore
import SwiftUI
import SyncEngine
import UIKit

/// Production `AppDependencies` composition: the graph `AppModelWiringTests` builds from fakes
/// (ARCHITECTURE.md), with real conformances, wired to the shared `PlaybackHardware` singleton
/// `RootView` threads through every rebuild.
///
/// `SyncEngine`/`CoverImageClient`/`PlaybackSessionCoordinator` bind to a server config at
/// construction, but the server is only known once an account exists. An unauthenticated launch
/// uses a setup-only graph, or the podcasts-only runtime graph when its device-local flag is set
/// (the same runtime graph with no Audiobookshelf context); a pending-removal launch a narrower
/// removal-only graph. `RootView` rebuilds setup only after the journal is cleared.
@MainActor
final class AppEnvironment {
  enum Mode: Equatable, Sendable {
    /// Use the setup-only graph when there is no account and no interrupted removal to resume.
    case automatic
    /// Build every authenticated runtime service. Tests use this by default to inspect the full
    /// graph.
    case runtime
  }

  enum Composition: Equatable, Sendable {
    case setup
    case runtime
    case removalPending
    /// The device-local podcasts-only mode with no account. It is the runtime graph with the
    /// Audiobookshelf context absent: the download, RSS, playback, Smart List and storage services
    /// are real, while every server-bound service is a named no-op.
    case podcastsOnly

    /// Whether this graph has a player, library and Smart Lists: the connected runtime and the
    /// podcasts-only runtime. Setup and removal-only graphs have none.
    var hasPlaybackGraph: Bool { self == .runtime || self == .podcastsOnly }
  }

  /// The process's single `ScenePhase` adapter, fed only by `SceneRegistry`. A per-environment one
  /// would leave `sharedServices`' cached `ServerReachabilityMonitor` deaf to the scene after the
  /// first rebuild, silently ending its foreground-gated recovery probing.
  /// `NetworkConditionsReducer` is immune: it uses `NWPathMonitor`.
  static let sharedLifecycle = ScenePhaseAppLifecycle(
    backgroundTaskProviding: RealBackgroundTaskProviding(application: .shared))

  let runtimePlayback: RuntimePlayback?
  let dependencies: AppDependencies
  let coverImageClient: CoverImageClient
  let artworkClient: ProviderArtworkClient
  /// The account's cover colour, shared by the shell's surfaces and the background writers.
  let paletteService: CoverPaletteService
  let composition: Composition
  /// Reader-specific boundaries stay in the App composition because Core's AppDependencies is
  /// frozen at the renderer boundary. Detail and reader views receive these same
  /// instances for the lifetime of one environment.
  let readerStateReading: any ReaderStateReading
  /// An audiobook's companion PDFs: the stored set joined with each file's download row, plus the
  /// viewer's device-local page memory.
  let supplementReading: any ItemSupplementReading
  /// The detail screen's Contents tab reads an EPUB's navigation document. Its own extractor,
  /// never the reader's renderer: a screen sharing the renderer could close the live publication
  /// out from under the reading page.
  let readerTableOfContents: any EPUBTableOfContentsReading
  /// Where a parsed navigation document is kept, so the Contents tab outlives the downloaded file
  /// and no viewing re-parses one it has already read.
  let readerContentsAccess: any EbookTableOfContentsAccess
  /// The listen offer's own text extractor, for the same reason as `readerTableOfContents`.
  let readerText: any EPUBTextReading
  let readerProgress: any ReaderProgressAccessing
  let readerPreferencesStore: any ReaderPreferencesStoring
  let requestLocalSessionUploadDrain: @concurrent @Sendable () async -> Void
  /// Nil on the setup and removal-only graphs, which have no account to list episodes for.
  let smartListServices: SmartListServices?

  private let database: AppDatabase
  private let accountDAO: AccountDAO
  private let lifecycle: ScenePhaseAppLifecycle
  /// Nil on the setup and removal-only graphs, which compose no engine.
  private let syncEngine: SyncEngine?
  private var followedShowArtworkWarmPass: FollowedShowArtworkWarmPass? = nil
  private var coverPaletteBackfill: CoverPaletteBackfill? = nil
  private let libraryCacheLifecycleTask: Task<Void, Never>?
  private let downloadAutomationTasks: [Task<Void, Never>]
  /// The once-per-launch convergence pass over server-save attempts whose last network
  /// result the previous process never recorded. Nil outside the runtime composition.
  private let nativeEpisodeServerSaveRecoveryTask: Task<Void, Never>?
  /// Drains the outbox when the server stops being unreachable. Nil outside the runtime composition.
  private let outboxReachabilityDrainTask: Task<Void, Never>?
  private let queueAutoDownloadReconciler: QueueAutoDownloadReconciler?
  private let storageCeilingCoordinator: StorageCeilingCoordinator?
  /// The persisted projection consumed by the Downloads screen's `StorageModel`.
  let storageCeilingSummaryReading: any StorageCeilingSummaryReading
  /// Every show's own Trim Silences setting, both spines merged, for the show settings page and
  /// the speed card. `nil` outside the runtime composition.
  let trimSilencesShowSettings: RoutingTrimSilencesShowSettingsAccess?
  /// Every show's own Voice Boost setting, both spines merged, for the same surfaces and for the
  /// engine's observer. `nil` outside the runtime composition.
  let voiceBoostShowSettings: RoutingVoiceBoostShowSettingsAccess?
  /// Per-show intro and outro lengths, shared by playback preparation and Show Settings.
  let podcastCutStore: PodcastCutStore?
  /// `nil` on the setup-only graph (no account, so no shared client/bridge exists yet).
  /// Composition tests use this to prove the wiring and dedup guarantees.
  let authRecoveryModel: AuthRecoveryModel?
  /// The account-lifetime reachability projection from the same shared-services bundle as
  /// the live client. `nil` on setup/removal compositions that have no configured server client.
  let connectivityModel: ConnectivityModel?
  /// Endpoint selection is runtime-only; setup and interrupted-removal compositions leave it nil.
  let endpointSwitchCoordinator: EndpointSwitchCoordinator?
  /// The account-free download coordinator this graph owns. Nil on the setup and removal-only
  /// graphs, which compose no download spine; a replacement graph tears the outgoing one down only
  /// when the shared-services cache did not hand both graphs the same instance.
  let downloadCoordinator: DownloadCoordinator?
  /// Settings' account-scoped server-address model; nil before an account exists.
  let serverAddressesModel: ServerAddressesModel?
  /// Settings › About › Report a Problem reads through these. The export directory sits under
  /// the diagnostics root that both account-removal coordinators delete.
  let problemReportSources: ProblemReportSources
  let diagnosticsExportDirectory: URL

  /// The graph a launch composes. A removal in flight outranks everything, including a forced
  /// `.runtime`. The podcasts-only flag decides only inside the unauthenticated half of the setup
  /// predicate: an authenticated account with library selection pending still gets setup's library
  /// step, and an authenticated account with selection complete runs the full app.
  static func launchComposition(
    removalIsPending: Bool,
    mode: Mode,
    isAuthenticated: Bool,
    selectionMode: LibrarySelectionMode?,
    podcastsOnlyModeEnabled: Bool
  ) -> Composition {
    if removalIsPending { return .removalPending }
    guard mode == .automatic else { return .runtime }
    if isAuthenticated == false {
      return podcastsOnlyModeEnabled ? .podcastsOnly : .setup
    }
    return selectionMode == .pending ? .setup : .runtime
  }

  init(
    hardware: PlaybackHardware,
    mode: Mode = .runtime,
    database: AppDatabase,
    accountState: AccountLaunchState? = nil,
    applicationSupportDirectory: URL? = nil,
    defaults: UserDefaults = .standard,
    continuing: RuntimePlayback? = nil
  ) {
    self.database = database
    let coverPaletteRecordStore = CoverPaletteRecordStore(database: database)
    let accountDAO = AccountDAO(database: database)
    self.accountDAO = accountDAO

    // The service namespace literals below are always non-empty, so these initializers cannot
    // actually throw. Both credential classes use device-only Keychain items (SECURITY.md).
    let tokenStore = try! KeychainTokenStore()
    let customHeaderStore = try! KeychainCustomHeaderStore()
    let feedCredentialStore = try! KeychainFeedCredentialStore()
    // The v63 database migration ran when the database opened; the Keychain item must be under
    // the account's credential namespace before any service below reads tokens.
    _ = CredentialNamespaceMigration.run(accountDAO: accountDAO, tokenStore: tokenStore)
    // `AccountRemover` is shared by the setup-only lifecycle and by the
    // `AccountRemovalCoordinator` sequence composed for authenticated logout or pending removal.
    let accountRemover = AccountRemover(database: database)

    let diagnosticsStore = DiagnosticsStore(database: database)
    let lifecycle = Self.sharedLifecycle
    self.lifecycle = lifecycle

    // The launch graph is handed what the bootstrap read, so a failed read there is an error
    // state rather than a setup screen. A replacement graph follows a login or a removal that
    // just wrote these rows, and reads them itself.
    let account = accountState.map(\.account) ?? (try? accountDAO.fetch())
    let diagnosticsRootURL = DiagnosticsLocations.root(
      applicationSupportDirectory: applicationSupportDirectory ?? AppEnvironment.applicationSupportDirectory())
    diagnosticsExportDirectory = DiagnosticsLocations.exports(root: diagnosticsRootURL)
    problemReportSources = ProblemReportComposition.sources(
      accountDAO: accountDAO,
      accountEndpointDAO: AccountEndpointDAO(database: database),
      diagnosticsStore: diagnosticsStore,
      metricKitDirectory: DiagnosticsLocations.metricKit(root: diagnosticsRootURL))
    let removalIsPending =
      accountState?.removalIsPending
      ?? (((try? AccountRemovalJournalStore(database: database).fetch()) ?? nil) != nil)
    let serverConfigFactory = ABSServerConfigFactory(customHeaderStore: customHeaderStore)
    let artwork = Self.makeArtworkComposition(
      account: account,
      serverConfigFactory: serverConfigFactory,
      feedCredentialStore: feedCredentialStore,
      coverPaletteRecordStore: coverPaletteRecordStore)
    let coverImageClient = artwork.coverImageClient
    let artworkClient = artwork.artworkClient
    let clearCachedArtwork = artwork.clearCachedArtwork
    self.artworkClient = artworkClient
    paletteService = artwork.paletteService
    let setupAccountLifecycle = AccountLifecycleService(
      tokenStore: tokenStore,
      accountDAO: accountDAO,
      accountEndpointDAO: AccountEndpointDAO(database: database),
      accountRemover: accountRemover,
      customHeaderStore: customHeaderStore,
      clearCachedArtwork: clearCachedArtwork
    )

    // A launch graph takes the flag the bootstrap already read; a rebuilt graph reads it here.
    // `launchComposition` decides how it combines with the account and the removal journal. The
    // mode never applies beside an account row whose token cannot be read (a restore keeps the
    // row but not the device-only Keychain item): that row is the connected app's, and setup's
    // login recovers it. Clearing the flag here keeps it from both the composition and the setup
    // graph's launch presentation.
    let isAuthenticated = setupAccountLifecycle.isAuthenticated
    let podcastsOnlyModeEnabled =
      (accountState?.podcastsOnlyModeEnabled
        ?? PodcastsOnlyModePreference.isEnabled(defaults: defaults))
      && (account == nil || isAuthenticated)
    let launchComposition = Self.launchComposition(
      removalIsPending: removalIsPending,
      mode: mode,
      isAuthenticated: isAuthenticated,
      selectionMode: account?.librarySelectionMode,
      podcastsOnlyModeEnabled: podcastsOnlyModeEnabled)

    if launchComposition == .setup || launchComposition == .removalPending {
      continuing?.retire()
      runtimePlayback = nil
      // Neither graph has a runtime, so both leave every runtime-only service inert. The
      // podcasts-only mode takes the runtime path below with no Audiobookshelf context.
      self.coverImageClient = coverImageClient
      authRecoveryModel = nil
      connectivityModel = nil
      endpointSwitchCoordinator = nil
      downloadCoordinator = nil
      serverAddressesModel = nil
      readerStateReading = NoOpReaderStateReading()
      supplementReading = NoOpItemSupplementReading()
      readerTableOfContents = NoOpEPUBTableOfContentsReading()
      readerContentsAccess = NoOpEbookTableOfContentsAccess()
      readerText = NoOpEPUBTextReading()
      readerProgress = NoOpReaderProgressAccess()
      readerPreferencesStore = NoOpReaderPreferencesStore()
      requestLocalSessionUploadDrain = {}
      smartListServices = nil
      syncEngine = nil
      downloadAutomationTasks = []
      nativeEpisodeServerSaveRecoveryTask = nil
      outboxReachabilityDrainTask = nil
      queueAutoDownloadReconciler = nil
      storageCeilingCoordinator = nil
      storageCeilingSummaryReading = NoOpStorageCeilingSummaryStore()
      trimSilencesShowSettings = nil
      podcastCutStore = nil
      voiceBoostShowSettings = nil
      libraryCacheLifecycleTask = nil

      composition = launchComposition
      if launchComposition == .removalPending {
        // Removal-journal invariant: while a confirmed removal is durable, this launch may only
        // compose the coordinator and inert boundaries needed to finish it. No authenticated
        // client, sync subscription, download scheduler, podcast service, or account-owned-data
        // mutation is started until the journal has been cleared and RootView rebuilds normally.
        dependencies = Self.makeRemovalDependencies(
          account: Self.makePendingRemovalAccountLifecycle(
            database: database,
            accountDAO: accountDAO,
            tokenStore: tokenStore,
            customHeaderStore: customHeaderStore,
            accountRemover: accountRemover,
            applicationSupportDirectory: applicationSupportDirectory,
            diagnosticsRootURL: diagnosticsRootURL,
            clearCachedArtwork: clearCachedArtwork),
          database: database,
          hardware: hardware,
          lifecycle: lifecycle,
          diagnostics: diagnosticsStore)
      } else {
        // Setup cancels any refresh a previous authenticated graph scheduled. The podcasts-only
        // mode never reaches this branch: it schedules its own.
        PodcastBackgroundRefreshHardware.cancelScheduledRefresh()
        dependencies = Self.makeSetupDependencies(
          account: setupAccountLifecycle,
          database: database,
          accountDAO: accountDAO,
          hardware: hardware,
          lifecycle: lifecycle,
          diagnostics: diagnosticsStore,
          serverConfigFactory: serverConfigFactory,
          tokenStore: tokenStore,
          customHeaderStore: customHeaderStore,
          clearCachedArtwork: clearCachedArtwork,
          podcastsOnlyModeEnabled: podcastsOnlyModeEnabled
        )
      }
      return
    }
    composition = launchComposition
    let identity = launchComposition == .podcastsOnly ? nil : account.flatMap(AccountIdentity.init(record:))
    let playback: RuntimePlayback
    if let continuing, continuing.canContinue(hardware: hardware, identity: identity) {
      playback = continuing
    } else {
      continuing?.retire()
      playback = RuntimePlayback(hardware: hardware, identity: identity)
    }
    runtimePlayback = playback
    let graph = Self.makeRuntimeGraph(
      playbackOwner: playback,
      hardware: hardware,
      database: database,
      accountDAO: accountDAO,
      lifecycle: lifecycle,
      diagnostics: diagnosticsStore,
      diagnosticsRootURL: diagnosticsRootURL,
      owner: launchComposition == .podcastsOnly ? .podcastsOnly : .audiobookshelf(account),
      artwork: artwork,
      setupAccountLifecycle: setupAccountLifecycle,
      podcastsOnlyModeEnabled: podcastsOnlyModeEnabled,
      removalIsPending: removalIsPending,
      tokenStore: tokenStore,
      customHeaderStore: customHeaderStore,
      feedCredentialStore: feedCredentialStore,
      accountRemover: accountRemover,
      serverConfigFactory: serverConfigFactory,
      applicationSupportDirectory: applicationSupportDirectory,
      defaults: defaults)
    self.coverImageClient = graph.coverImageClient
    self.smartListServices = graph.smartListServices
    self.followedShowArtworkWarmPass = graph.followedShowArtworkWarmPass
    self.coverPaletteBackfill = graph.coverPaletteBackfill
    self.libraryCacheLifecycleTask = graph.libraryCacheLifecycleTask
    self.syncEngine = graph.syncEngine
    self.queueAutoDownloadReconciler = graph.queueAutoDownloadReconciler
    self.storageCeilingCoordinator = graph.storageCeilingCoordinator
    self.downloadAutomationTasks = graph.downloadAutomationTasks
    self.nativeEpisodeServerSaveRecoveryTask = graph.nativeEpisodeServerSaveRecoveryTask
    self.outboxReachabilityDrainTask = graph.outboxReachabilityDrainTask
    authRecoveryModel = graph.authRecoveryModel
    connectivityModel = graph.connectivityModel
    endpointSwitchCoordinator = graph.endpointSwitchCoordinator
    downloadCoordinator = graph.downloadCoordinator
    serverAddressesModel = graph.serverAddressesModel
    readerStateReading = graph.readerStateReading
    supplementReading = graph.supplementReading
    readerTableOfContents = graph.readerTableOfContents
    readerContentsAccess = graph.readerContentsAccess
    readerText = graph.readerText
    readerProgress = graph.readerProgress
    readerPreferencesStore = graph.readerPreferencesStore
    requestLocalSessionUploadDrain = graph.requestLocalSessionUploadDrain
    storageCeilingSummaryReading = graph.storageCeilingSummaryReading
    trimSilencesShowSettings = graph.trimSilencesShowSettings
    podcastCutStore = PodcastCutStore(
      database: database, accountID: launchComposition == .podcastsOnly ? nil : account?.id)
    voiceBoostShowSettings = graph.voiceBoostShowSettings
    dependencies = graph.dependencies
  }

  /// Feeds a `ScenePhase` into the lifecycle adapter (ARCHITECTURE.md). Production goes
  /// through `SceneRegistry`, which aggregates every scene first; this is the direct route.
  func handleScenePhase(_ phase: ScenePhase) {
    lifecycle.handle(scenePhase: phase)
  }

  /// Purges prepared artwork before `RootView` replaces this environment at a login or logout
  /// boundary, so the process-wide cache does not retain images from the outgoing composition.
  func purgePreparedArtwork() {
    PreparedArtworkCache.shared.removeAll()
    // The incoming account's cover pass reloads its own shapes from its table.
    DetailArtwork.shapes.removeAll()
  }

  /// Shuts down this environment's sync engine before `RootView` replaces it (ARCHITECTURE.md).
  /// The lifecycle stream is process-wide, so an outgoing engine that anything still retains would
  /// otherwise keep answering `.foreground`. Not awaited: the replacement happens synchronously on
  /// the main actor, and nothing in the new graph waits for the old traversal to unwind. Removal
  /// awaits the same shutdown itself, so after a removal this is a no-op.
  @discardableResult
  func shutDownSync() -> Task<Void, Never>? {
    outboxReachabilityDrainTask?.cancel()
    guard let syncEngine else { return nil }
    return Task { await syncEngine.shutdown() }
  }

  isolated deinit {
    libraryCacheLifecycleTask?.cancel()
    for task in downloadAutomationTasks { task.cancel() }
    nativeEpisodeServerSaveRecoveryTask?.cancel()
    outboxReachabilityDrainTask?.cancel()
  }
}

extension AppEnvironment {
  /// A fresh archive model per window: each window owns its own Undo opportunity.
  func makeEpisodeArchive() -> EpisodeArchiveModel {
    EpisodeArchiveModel(store: EpisodeArchiveStore(database: database))
  }
}
