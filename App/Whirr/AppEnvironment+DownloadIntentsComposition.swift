import Persistence
import SyncEngine

extension AppEnvironment {
  /// One pinned-list store behind the reconciler, the declining wrapper and the Collections
  /// `PinnedListDownloads`, and the one hand-download intent chain both `AppDependencies` and the
  /// episode-intents factory receive.
  struct DownloadIntentsComposition {
    let pinnedListStore: PinnedListStore
    let pinnedListReconciler: PinnedListDownloadReconciler?
    let handDownloadIntents: any DownloadIntents
  }

  @MainActor
  static func makeDownloadIntentsComposition(
    database: AppDatabase,
    audiobookshelf: AudiobookshelfContext?,
    downloadCoordinator: DownloadCoordinator,
    diagnostics: DiagnosticsStore,
    smartListDownloadStore: SmartListDownloadStore
  ) -> DownloadIntentsComposition {
    // Built before the sync engine so the list refresh can run a pass.
    // Its own requests and releases reach the coordinator directly; only the listener's hand
    // actions go through the declining wrapper, so a pass never declines anything.
    let pinnedListStore = PinnedListStore(database: database)
    let pinnedListReconciler = audiobookshelf?.account?.id.map {
      PinnedListDownloadReconciler(
        accountID: $0, store: pinnedListStore,
        requesting: downloadCoordinator.requests(from: .pinnedList),
        diagnostics: diagnostics)
    }
    // Pinned lists are Audiobookshelf collections, so the mode omits this link entirely.
    let pinnedDecliningIntents: any DownloadIntents =
      audiobookshelf?.account?.id.map {
        PinnedListDecliningDownloadIntents(
          wrapping: downloadCoordinator, declining: pinnedListStore, accountID: $0)
      } ?? downloadCoordinator
    // Smart lists decline native episodes signed out too, so this wrapper is always present.
    let smartDecliningIntents: any DownloadIntents = SmartListDecliningDownloadIntents(
      wrapping: pinnedDecliningIntents, declining: smartListDownloadStore,
      accountID: audiobookshelf?.account?.id)
    // Up Next exists only signed in on the connected path. The mode has the device-owned queue, so
    // its RSS episodes keep the same decline behaviour.
    let handDownloadIntents: any DownloadIntents
    if let accountId = audiobookshelf?.account?.id {
      handDownloadIntents = UpNextDecliningDownloadIntents(
        wrapping: smartDecliningIntents,
        declining: ListeningQueueStore(database: database, accountId: accountId))
    } else if audiobookshelf == nil {
      handDownloadIntents = UpNextDecliningDownloadIntents(
        wrapping: smartDecliningIntents,
        declining: ListeningQueueStore(database: database))
    } else {
      handDownloadIntents = smartDecliningIntents
    }
    return DownloadIntentsComposition(
      pinnedListStore: pinnedListStore,
      pinnedListReconciler: pinnedListReconciler,
      handDownloadIntents: handDownloadIntents)
  }
}
