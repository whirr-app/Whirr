import ABSApi
import Persistence
import SyncEngine

extension AppEnvironment {
  struct ItemDetailServicesComposition {
    let extrasAccess: any ItemDetailExtrasAccess
    let ebookDelivery: any EbookDelivering
    let historyAccess: any ListeningHistoryProviding
    let listeningStatsAccess: any ListeningStatsProviding
    let nativeListeningLedger: NativeListeningLedgerStore
  }

  /// The four item-detail services. With no Audiobookshelf context the three server-backed ones
  /// are named no-ops, and the stats provider is still merged: with no server the device ledger is
  /// the whole figure and a refresh reports success.
  @MainActor
  static func makeItemDetailServicesComposition(
    database: AppDatabase,
    audiobookshelf: AudiobookshelfContext?
  ) -> ItemDetailServicesComposition {
    // Account-keyed, on demand, never started from background. Readers see the server's figures
    // with this device's native listening added; refreshes reach the server coordinator alone.
    let nativeListeningLedger = NativeListeningLedgerStore(database: database)
    guard let client = audiobookshelf?.client else {
      return ItemDetailServicesComposition(
        extrasAccess: NoOpItemDetailExtrasAccess(),
        ebookDelivery: NoOpEbookDelivering(),
        historyAccess: NoOpListeningHistoryProviding(),
        listeningStatsAccess: MergedListeningStatsProvider(
          server: nil, ledger: nativeListeningLedger),
        nativeListeningLedger: nativeListeningLedger)
    }
    // Both are on-demand-only boundaries (no `ValueObservation` stream to subscribe to), so unlike
    // `syncEngine`/`playbackCoordinator` there is nothing to kick off beyond construction; each
    // call composes its own fetch against the account current at call time.
    let extrasAccess = ItemDetailExtrasService(database: database, client: client)
    // Account-keyed and lazily read, so it needs no lifecycle hook beyond construction here.
    let ebookDelivery = EbookDeliveryService(client: client, database: database)
    let historyAccess = ListeningHistoryCoordinator(client: client, database: database)
    let listeningStatsAccess = MergedListeningStatsProvider(
      server: ListeningStatsCoordinator(client: client, database: database),
      ledger: nativeListeningLedger)

    return ItemDetailServicesComposition(
      extrasAccess: extrasAccess,
      ebookDelivery: ebookDelivery,
      historyAccess: historyAccess,
      listeningStatsAccess: listeningStatsAccess,
      nativeListeningLedger: nativeListeningLedger)
  }
}
