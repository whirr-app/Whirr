import ABSApi
import AppModel
import Foundation
import Persistence
import SyncEngine

extension AppEnvironment {
  @MainActor
  static func makeRemovalDependencies(
    account: any AccountLifecycle,
    database: AppDatabase,
    hardware: PlaybackHardware,
    lifecycle: ScenePhaseAppLifecycle,
    diagnostics: DiagnosticsStore
  ) -> AppDependencies {
    AppDependencies.platform(
      player: hardware.player,
      library: DefaultLibraryReading(database: database),
      reader: ReadiumEPUBRenderer(),
      networkConditions: SetupNetworkConditions(),
      account: account,
      sync: SetupSyncCoordinator(),
      playbackSync: InertPlaybackSync(),
      appLifecycle: lifecycle,
      diagnostics: diagnostics,
      // This whole composition exists because the journal read said a removal survived to this
      // launch, so `RootModel.init` can raise the removal gate before the first frame rather
      // than a scheduling hop into it. Reasserting the known answer
      // instead of re-reading the journal.
      isRemovalPendingSynchronously: { true })
  }

  @MainActor
  static func makeSetupDependencies(
    account: any AccountLifecycle,
    database: AppDatabase,
    accountDAO: AccountDAO,
    hardware: PlaybackHardware,
    lifecycle: ScenePhaseAppLifecycle,
    diagnostics: DiagnosticsStore,
    serverConfigFactory: ABSServerConfigFactory,
    tokenStore: KeychainTokenStore,
    customHeaderStore: any CustomHeaderStoring,
    clearCachedArtwork: @escaping @Sendable () async -> Void,
    podcastsOnlyModeEnabled: Bool
  ) -> AppDependencies {
    let libraryReading = DefaultLibraryReading(database: database)
    let librarySelectionStore = LibrarySelectionStore(database: database)
    return AppDependencies.platform(
      player: hardware.player,
      library: libraryReading,
      reader: ReadiumEPUBRenderer(),
      networkConditions: SetupNetworkConditions(),
      account: account,
      sync: SetupSyncCoordinator(),
      playbackSync: InertPlaybackSync(),
      appLifecycle: lifecycle,
      diagnostics: diagnostics,
      // Setup is composed with the flag set only for an account still choosing libraries, which
      // outranks the mode at launch; the value reaches the logout copy, which promises the return.
      isPodcastsOnlyModeEnabled: podcastsOnlyModeEnabled,
      isLibrarySelectionPending: { (try? accountDAO.fetch())?.librarySelectionMode == .pending },
      librarySelectionReading: librarySelectionStore,
      librarySelectionWriting: librarySelectionStore,
      librarySelectionDiscovery: Self.makeLibrarySelectionDiscovery(
        database: database,
        serverConfigFactory: serverConfigFactory,
        tokenStore: tokenStore,
        customHeaderStore: customHeaderStore,
        clearCachedArtwork: clearCachedArtwork),
      rssNotificationLifecycle: RSSNotificationLifecycleCoordinator(
        ledger: RSSNotificationLedgerStore(database: database),
        scheduler: PodcastLocalNotificationCenter.shared)
    )
  }

  /// The library discovery both the setup graph and the podcasts-only runtime graph carry, so a
  /// sign-in from Settings can list the server's libraries. It builds a client only inside the
  /// factory, when an account actually exists; composing it constructs nothing.
  @MainActor
  static func makeLibrarySelectionDiscovery(
    database: AppDatabase,
    serverConfigFactory: ABSServerConfigFactory,
    tokenStore: KeychainTokenStore,
    customHeaderStore: any CustomHeaderStoring,
    clearCachedArtwork: @escaping @Sendable () async -> Void
  ) -> LibrarySelectionDiscoveryService {
    let librarySelectionStore = LibrarySelectionStore(database: database)
    return LibrarySelectionDiscoveryService(
      database: database, selectionReading: librarySelectionStore,
      clientFactory: { account in
        guard let url = URL(string: account.serverBaseURL) else {
          throw LibrarySelectionDiscoveryError.malformedAccount
        }
        return ABSClient.production(
          server: try serverConfigFactory.make(for: url), account: try account.credentialTokenAccount,
          tokenStore: tokenStore, customHeaderStore: customHeaderStore,
          clearCachedArtwork: clearCachedArtwork)
      })
  }
}
