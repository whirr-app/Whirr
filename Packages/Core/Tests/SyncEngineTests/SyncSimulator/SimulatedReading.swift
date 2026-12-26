import Foundation
import GRDB
import Persistence
import TestSupport
import Testing

@testable import SyncEngine

/// A page of a book's ebook, by how far through it is. The location names the fraction, so one that
/// belongs to another page shows.
struct SimulatedPage: Sendable, Equatable {
  let percent: Int

  var fraction: Double { Double(percent) / 100 }
  var location: String { "epubcfi(/6/\(2 * (percent + 1))!/4/2)" }

  func move(by device: Int?, in book: SimulatedBook) -> SimulatedMove {
    let place = fraction * book.duration
    return SimulatedMove(device: device, book: book, kind: .seek, places: place...place, medium: .reading)
  }
}

/// What the reader and the item menu ask of the sync layer.
extension SimulatedDevice {
  func read(_ book: SimulatedBook, percent: Int) async throws {
    let page = SimulatedPage(percent: percent)
    // Opening saves nothing, and then only a page that differs is saved (`ReadingSessionTracker`).
    guard try await savedPage(of: book) != page.fraction else { return }
    try await write(page.move(by: index, in: book)) {
      try await $0.writeEbookPosition(
        itemID: book.id, readingPositionJSON: "{\"percent\":\(percent)}", ebookProgress: page.fraction,
        ebookLocation: page.location)
    }
  }

  /// The reader offers this on the last page only, and only for a book with no audio.
  func finishReading(_ book: SimulatedBook) async throws {
    try await read(book, percent: 100)
    guard hasDied == false else { return }
    try await write(SimulatedMove(device: index, book: book, kind: .finish, places: 0...0, medium: .reading)) {
      try await $0.markEbookAsFinished(itemID: book.id)
    }
  }

  func resetReading(_ book: SimulatedBook) async throws {
    moves.append(SimulatedMove(device: index, book: book, kind: .reset, places: 0...0, medium: .reading))
    try await process.items.resetEbookProgress(itemID: book.id)
  }

  private func savedPage(of book: SimulatedBook) async throws -> Double? {
    try await process.database.readAsync { db in
      guard let item = try ItemRecord.filter(Column("serverItemId") == book.id).fetchOne(db) else { return nil }
      return try MediaProgressRecord.filter(Column("itemId") == item.id).fetchOne(db)?.ebookProgress
    }
  }

  /// The reader starts its drain in a task of its own and goes on. Nothing else here is running, so the
  /// next drain to end is that one.
  private func write(
    _ move: SimulatedMove, _ write: (ItemProgressCoordinator) async throws -> Void
  ) async throws {
    let drains = process.itemDrains
    let ended = drains.count
    try await write(process.items)
    moves.append(move)
    await drains.waitUntil(count: ended + 1, timeout: 30)
  }
}

extension SimulatedDeviceState.Queued {
  init(_ operation: OutboxOperationRecord) {
    self.init(
      kind: operation.operationKind, state: operation.state, reachedAt: operation.reachedAt,
      isExplicitFinish: operation.payloadIsFinished == true
        && operation.coalescingKey.hasPrefix(OutboxStore.explicitCoalescingKeyPrefix)
        && (operation.podcastEpisodeId == nil || (operation.payloadCurrentTime ?? 0) > 0),
      medium: Self.medium(of: operation))
  }

  private static func medium(of operation: OutboxOperationRecord) -> SimulatedMedium? {
    switch OutboxOperationKind(rawValue: operation.operationKind) {
    case .ebookPosition: .reading
    case .progressReset where operation.payloadResetMedium == ProgressResetMedium.ebook.rawValue: .reading
    case .sharedFinish: nil
    default: .listening
    }
  }
}
