import Foundation
import GRDB
import Persistence

@testable import SyncEngine

/// What a listener does outside the player, as the app does it.
extension SimulatedDevice {
  func goOffline() {
    connection.isOnline = false
  }

  /// `AudiobookshelfAccountRuntime`'s recovery once the server answers again.
  func comeOnline() async {
    guard connection.isOnline == false else { return }
    connection.isOnline = true
    await process.drains.drainOutbox(now: process.clock.now(), randomUnit: { 0.5 })
    await process.drains.drainLocalSessionUploads(now: process.clock.now(), randomUnit: { 0.5 })
  }

  func pull() async {
    await process.engine.refresh()
  }

  func background() async {
    await process.engine.handleLifecycleTransition(.background)
  }

  func foreground() async {
    await process.engine.handleLifecycleTransition(.foreground)
  }

  /// The item names a show and not the episode, so the title is found by what the item is about.
  private func title(of kind: ResolutionOpenItem.Kind) async throws -> SimulatedBook? {
    let titles = titles
    return try await process.database.readAsync { db in
      try titles.first { title in
        let rows = try Self.rows(of: title, in: db)
        switch kind {
        case .progressConflict(let id):
          let conflict = try ProgressConflictRecord.fetchOne(db, key: id)
          return conflict.map { ($0.itemId, $0.podcastEpisodeId) == (rows.item, rows.episode) } ?? false
        case .skewConfirmation(_, let id):
          let session = try PlaybackSessionRecord.fetchOne(db, key: id)
          return session.map { ($0.itemId, $0.podcastEpisodeId) == (rows.item, rows.episode) } ?? false
        case .heldReset(let id, _):
          let reset = try OutboxOperationRecord.fetchOne(db, key: id)
          return reset.map { ($0.entityKey, $0.podcastEpisodeId) == (title.libraryItemID, rows.episode) } ?? false
        default: return false
        }
      }
    }
  }

  /// Answers the first item waiting for the user that the choice applies to. Returns its book.
  func resolve(_ choice: SimulatedEvent.Resolution) async throws -> SimulatedBook? {
    let center = process.resolutions
    for item in try await center.fetchOpenItems() {
      let title = try await title(of: item.kind)
      switch (item.kind, choice) {
      case (.progressConflict(let id), .keepThisDevice):
        try await center.keepLocalProgress(conflictId: id)
      case (.progressConflict(let id), .useServer):
        try await center.takeServerProgress(conflictId: id)
      case (.skewConfirmation(let operation, let session), .keepThisDevice):
        try await center.keepLocalSkew(operationId: operation, sessionId: session, now: process.clock.now())
      case (.skewConfirmation(let operation, let session), .useServer):
        try await center.takeServerSkew(operationId: operation, sessionId: session)
      case (.heldReset(let operation, _), .useServer):
        try await center.takeServerAfterReset(operationId: operation)
      case (.heldReset(let operation, true), .putBackSavedPlace):
        try await center.restoreSavedPlace(operationId: operation)
      default:
        continue
      }
      return title
    }
    return nil
  }
}
