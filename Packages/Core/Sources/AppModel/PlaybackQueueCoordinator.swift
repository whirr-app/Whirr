import Foundation
import Observation
import Persistence
import PlayerCore
import SyncEngine

/// Owns queue policy and chapter stops. The session owner executes a decision only
/// while it still holds the generation that requested it.
@MainActor @Observable final class PlaybackQueueCoordinator {
  struct Sources {
    let store: any ListeningQueueStoring
    let continuation: any PlaybackContinuationSource
  }

  let player: any PlaybackControlling
  @ObservationIgnored var sources: Sources
  @ObservationIgnored var isUnplayableOffline: (String, String?) -> Bool = { _, _ in false }
  @ObservationIgnored var loadedItem: () -> (id: String, episodeID: String?)? = { nil }

  var loadedBookID: String? {
    guard let item = loadedItem(), item.episodeID == nil else { return nil }
    return item.id
  }
  /// Up Next starts when the playing chapter ends rather than when the book does: a one-shot the
  /// listener chooses while an audiobook plays (`PlaybackQueueCoordinator+ChapterStop.swift`).
  var upNextAfterChapter = false
  /// The queued chapter whose row started the loaded book and whose end PlayerCore stops at, while
  /// the playhead is inside it. Up Next already starts at its end, so there is nothing to choose.
  var playingQueueChapter: ListeningQueueChapter?
  /// The first live Up Next row, which decides the playing chapter's stop
  /// (`PlaybackQueueCoordinator+ChapterStop.swift`).
  @ObservationIgnored var upNextFront: ListeningQueueItem?
  @ObservationIgnored var upNextFrontTask: Task<Void, Never>?
  // MARK: - Queue reconciliation (start and row removal are not one transaction)

  /// Whether this process has already settled the crash window below. Set by the first
  /// reconciliation and by any `start`, since a start this process made consumes its own row.
  var hasReconciledRetainedIdentity = false

  init(player: any PlaybackControlling, store: any ListeningQueueStoring, continuation: any PlaybackContinuationSource)
  {
    self.player = player
    sources = Sources(store: store, continuation: continuation)
  }

  deinit { upNextFrontTask?.cancel() }

  func remove(identity: ListeningIdentity) async throws {
    try await sources.store.remove(identity: identity)
  }

  func acknowledge(itemID: String, episodeID: String?, rowID: Int64?, displacing: ListeningIdentity? = nil) async {
    guard let identity = ListeningIdentity.resolving(itemID: itemID, episodeID: episodeID) else { return }
    if let displacing, displacing != identity {
      _ = try? await sources.store.acknowledgeStarted(identity: identity, rowID: rowID, returning: displacing)
    } else {
      try? await sources.store.acknowledgeStarted(identity: identity, rowID: rowID)
    }
  }

  /// Runs before a start does anything durable. A `.requested` start without a run intent ends the
  /// run unless it is the run's anchor episode; automatic starts and a list's own `.begin` never
  /// end it.
  internal func endRunForStartIfNeeded(
    itemID: String, episodeID: String?, origin: PlaybackStartFailure.Origin, run: RunIntent?
  ) async {
    guard origin == .requested, run == nil else { return }
    await sources.continuation.endRunUnlessAnchored(itemID: itemID, episodeID: episodeID)
  }

  /// Runs once a start succeeded. Only a generation this model still owns may write, which also
  /// keeps the write behind logout quiescence.
  internal func recordRunStart(
    itemID: String, episodeID: String?, origin: PlaybackStartFailure.Origin, run: RunIntent?,
    ownsGeneration: Bool
  ) async {
    guard ownsGeneration, let episodeID else { return }
    switch (run, origin) {
    case (.begin(let listID)?, _):
      await sources.continuation.recordListStart(itemID: itemID, episodeID: episodeID, listID: listID)
    case (nil, .listAdvance):
      await sources.continuation.recordListStart(itemID: itemID, episodeID: episodeID, listID: nil)
    case (nil, .requested), (nil, .queueAdvance):
      break
    }
  }

  /// `start` writes the retained bookmark when preparation succeeds, so on relaunch its first
  /// projection can name an identity whose queue row was never acknowledged before the process
  /// ended. One idempotent, position-independent `acknowledgeStarted` closes that window. It never
  /// starts playback, and it skips a finished bookmark: that title is not presented, so removing
  /// its Up Next row would silently lose a row while nothing is on screen.
  internal func reconcileQueueWithRetainedIdentityIfNeeded(_ bookmark: PlaybackBookmark?) async {
    guard hasReconciledRetainedIdentity == false, let bookmark, bookmark.isFinished == false
    else { return }
    hasReconciledRetainedIdentity = true
    guard
      let identity = ListeningIdentity.resolving(itemID: bookmark.serverItemId, episodeID: bookmark.episodeID)
    else { return }
    try? await sources.store.acknowledgeStarted(identity: identity, rowID: nil)
  }

  /// How far an automatic advance looks for a title it can play.
  static let offlineAdvanceLookahead = 20

  /// The first of an advance's candidates that isn't refused offline. With none, the first, which
  /// the gate then refuses with Retry, as a single candidate always was.
  internal func firstPlayableOffline<Candidate>(
    _ candidates: [Candidate], identity: (Candidate) -> (itemID: String, episodeID: String?)
  ) -> Candidate? {
    return candidates.first {
      let id = identity($0)
      return isUnplayableOffline(id.itemID, id.episodeID) == false
    } ?? candidates.first
  }

  /// The Up Next row an automatic advance starts: the first live row that can play.
  internal func nextPlayableQueueRow() async -> ListeningQueueItem? {
    let rows = await sources.store.peekLiveRows(limit: Self.offlineAdvanceLookahead)
    return firstPlayableOffline(rows) { ($0.identity.itemID, $0.identity.episodeID) }
  }
}
