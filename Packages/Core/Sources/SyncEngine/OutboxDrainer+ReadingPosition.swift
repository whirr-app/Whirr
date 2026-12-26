import ABSApi
import Foundation
import Persistence

/// A book has one server row and one `lastUpdate` for its reading and listening places, and the
/// server refuses listening older than that stamp. So this device sends whichever place it reached
/// first, each stamped with its own time, and never moves a stamp back to make room. Resetting the
/// reading place takes its turn in the same order.
extension OutboxDrainer {
  /// Whether `operation` is a reading position, or a reset of one, that must wait for older listening
  /// to the same book. A reset already under way does not stop for it.
  /// It never waits with an audio reset queued behind it. That reset may be withholding the listening
  /// (`OutboxStore.unsentResetEligibilitySQL`), so none of the three would ever go, and it has
  /// already given up the place that listening reached.
  func isBehindListening(_ operation: OutboxOperationRecord) async -> Bool {
    let isEbookReset =
      operation.operationKind == OutboxOperationKind.progressReset.rawValue
      && operation.progressResetMedium == .ebook && operation.progressResetPhase == .resolve
    guard isEbookReset || operation.operationKind == OutboxOperationKind.ebookPosition.rawValue,
      let reachedAt = operation.reachedAt, let listenedAt = await unsentListening(for: operation)
    else { return false }
    guard reachedAt > listenedAt else { return false }
    let queued = (try? outboxStore.fetchQueued(accountId: accountId, entityKey: operation.entityKey)) ?? []
    return queued.contains {
      $0.operationKind == OutboxOperationKind.progressReset.rawValue
        && $0.payloadResetMedium == ProgressResetMedium.audio.rawValue
    } == false
  }

  /// Sends the reading positions whose listening has now gone.
  func drainWaitingReadings(now: Date, randomUnit: @Sendable @escaping () -> Double) async {
    let books = booksWithAWaitingReading
    booksWithAWaitingReading = []
    for book in books { await drainEntityQueue(book, now: now, randomUnit: randomUnit) }
  }

  /// When this device last listened to the book or episode `operation` is for, if that is unsent.
  func unsentListening(for operation: OutboxOperationRecord, offlineOnly: Bool = false) async -> Date? {
    try? await mediaProgressDAO.unsentListeningReachedAtAsync(
      accountId: accountId, serverItemId: operation.entityKey, podcastEpisodeId: operation.podcastEpisodeId,
      offlineOnly: offlineOnly)
  }

  /// GETs the row, then decides whether the reading is still wanted and what stamp it carries.
  /// `listenedAt` is later listening waiting behind this reading.
  func readingDispatch(
    _ operation: OutboxOperationRecord, isStale: Bool, listenedAt: Date?
  ) async -> PlaceDispatch {
    let row: MediaProgress?
    switch await fetchProgressRow(libraryItemID: operation.entityKey, episodeServerID: nil) {
    case .success(let fetched): row = fetched
    case .failure(let outcome): return .failed(outcome)
    }
    let reachedAt = clamped(operation.reachedAt)
    guard let row, let serverStamp = row.lastUpdate else {
      return .send(lastUpdate: reachedAt, createsRow: row == nil && reachedAt != nil && listenedAt != nil)
    }
    if listenedAt != nil, isFromACutOffAttempt(row, of: operation) {
      return .send(lastUpdate: reachedAt, createsRow: false)
    }
    // The wire format is whole milliseconds.
    let afterRow = serverStamp.addingTimeInterval(0.001)
    if isStale {
      if await isFromOwnListening(row, of: operation) {
        return .send(lastUpdate: max(afterRow, reachedAt ?? afterRow), createsRow: false)
      }
      guard let reachedAt, serverStamp <= reachedAt else { return .superseded }
      return .send(lastUpdate: reachedAt, createsRow: false)
    }
    // Stamped on arrival, it would make the server refuse the listening. If the row is already as
    // new as that listening, it is refused whatever this carries.
    guard let reachedAt, let listenedAt = clamped(listenedAt), max(reachedAt, afterRow) <= listenedAt else {
      return .send(lastUpdate: nil, createsRow: false)
    }
    return .send(lastUpdate: max(reachedAt, afterRow), createsRow: false)
  }

  /// An earlier attempt created this row and was cut off before the second PATCH gave it its time.
  private func isFromACutOffAttempt(_ row: MediaProgress, of operation: OutboxOperationRecord) -> Bool {
    operation.attempts > 1 && (row.currentTime ?? 0) == 0 && row.isFinished == false
      && row.ebookProgress == operation.payloadEbookProgress
  }

  /// This device's own upload created this row, which the server stamped on arrival, so its time says
  /// nothing about who read last. Known by a row with no reading place, at the listening place saved
  /// here, for a book this device has never pulled a row for. One it had pulled may have had its
  /// reading place reset elsewhere.
  private func isFromOwnListening(_ row: MediaProgress, of operation: OutboxOperationRecord) async -> Bool {
    guard (row.ebookProgress ?? 0) == 0, row.ebookLocation == nil,
      let currentTime = row.currentTime, currentTime > 0,
      let local = try? await mediaProgressDAO.fetchCurrentForServerItemAsync(
        accountId: accountId, serverItemId: operation.entityKey)
    else { return false }
    return local.serverProgressId == nil && abs(local.currentTime - currentTime) < 0.001
  }

  func clamped(_ date: Date?) -> Date? {
    guard let date else { return nil }
    let observedServerOffset = (try? observedServerTime.fetchOffset(accountId: accountId)) ?? nil
    return clampSyncTimestamps(
      startedAt: date, updatedAt: date, now: clock(), observedServerOffset: observedServerOffset
    ).updatedAt
  }
}
