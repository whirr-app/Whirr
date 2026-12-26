import ABSApi
import Foundation
import Persistence

/// Whether a place or finish waiting to be sent is still wanted, and the time it carries (PSW.3,
/// API-CONVENTIONS rule 11). A PATCH overwrites the server's row whatever its age and stamps it on
/// arrival, and the server then refuses listening older than that stamp. So an automatic one is judged
/// against the row first if it is any of these:
/// - stale: another device may have moved on since;
/// - sent before with no usable answer: it may have landed, and sent again it would be stamped later
///   than places reached since;
/// - behind later listening not yet sent: a book finished offline and played again would stay finished.
extension OutboxDrainer {
  enum PlaceDispatch {
    /// Send, stamped with when the write was reached, or on arrival if `nil`.
    /// `createsRow`: the server has no row, so the PATCH must be sent again for its stamp to count.
    case send(lastUpdate: Date?, createsRow: Bool)
    /// The server already holds a newer write, or this one, or a stream's later place is on its way:
    /// send nothing, and acknowledge so the row goes and the next pull applies the server's value.
    case superseded
    case failed(OutboxAcknowledgementPolicy.AttemptOutcome)
  }

  /// Explicit user operations go as they are: a deliberate action overrides by intent.
  func placeDispatch(
    _ operation: OutboxOperationRecord, episodeServerID: String?, now: Date
  ) async -> PlaceDispatch {
    guard Self.isAutomaticProgress(operation) else { return .send(lastUpdate: nil, createsRow: false) }
    let dispatch = await dispatchBeforeStreams(operation, episodeServerID: episodeServerID, now: now)
    // Asked last: the stream may have moved on while the server's row was being read.
    if case .send = dispatch, await isOvertakenByAStream(operation) { return .superseded }
    return dispatch
  }

  private func dispatchBeforeStreams(
    _ operation: OutboxOperationRecord, episodeServerID: String?, now: Date
  ) async -> PlaceDispatch {
    // Streams do not count: the server takes their `/sync` whatever its time, and reading the row would
    // leave time for one to land and be overwritten.
    let hasLaterDownload = await laterUnsentListening(than: operation, offlineOnly: true) != nil
    let isStale = Self.isStale(operation, now: now)
    let wasSentBefore = operation.attempts > 1
    guard isStale || wasSentBefore || hasLaterDownload else {
      return .send(lastUpdate: nil, createsRow: false)
    }
    let row: MediaProgress?
    switch await fetchProgressRow(libraryItemID: operation.entityKey, episodeServerID: episodeServerID) {
    case .success(let fetched): row = fetched
    case .failure(let outcome): return .failed(outcome)
    }
    let reachedAt = clamped(operation.reachedAt)
    guard let row else { return .send(lastUpdate: reachedAt, createsRow: hasLaterDownload) }
    if isStale {
      return Self.outranks(row, operation, reachedAt: reachedAt)
        ? .superseded : .send(lastUpdate: reachedAt, createsRow: false)
    }
    if await isAlreadyCovered(operation, by: row) { return .superseded }
    guard let reachedAt, let serverStamp = row.lastUpdate else {
      return .send(lastUpdate: reachedAt, createsRow: false)
    }
    // Never earlier than the row it replaces, or other devices would not see it.
    return .send(lastUpdate: max(reachedAt, serverStamp.addingTimeInterval(0.001)), createsRow: false)
  }

  /// A stale place gives way to anything the server took later. One with no reached-at (queued before
  /// v113) gives way to any stamped row: its age is unknown, and rewinding is the failure this guards
  /// against. A finish has nothing to add to a finished row but a later time.
  private static func outranks(
    _ row: MediaProgress, _ operation: OutboxOperationRecord, reachedAt: Date?
  ) -> Bool {
    if operation.coalescingKey.hasPrefix(OutboxStore.playbackFinishedCoalescingKeyPrefix), row.isFinished {
      return true
    }
    guard let serverStamp = row.lastUpdate else { return false }
    return reachedAt.map { serverStamp > $0 } ?? true
  }

  /// A recent place gives way once it has landed, or this device has sent a later one. The row's time
  /// alone does not decide, since it can be this device's own earlier write arriving.
  private func isAlreadyCovered(_ operation: OutboxOperationRecord, by row: MediaProgress) async -> Bool {
    if Self.holds(row, operation) { return true }
    let hasSentLater = try? await mediaProgressDAO.hasSentPlaceSinceAsync(
      operation, serverPlace: row.currentTime ?? 0, serverIsFinished: row.isFinished)
    return hasSentLater == true
  }

  /// Whether the server's row already says what this write would make it say.
  private static func holds(_ server: MediaProgress, _ operation: OutboxOperationRecord) -> Bool {
    let finishes = operation.payloadIsFinished == true
    guard server.isFinished == finishes else { return false }
    guard let position = operation.payloadCurrentTime, position > 0 || finishes == false else { return finishes }
    return server.currentTime.map { abs($0 - position) < 0.001 } ?? false
  }

  /// Whether a stream of the same title has a later place queued, on its way or already answered. That
  /// place leaves by the session's own queue, at the same time as this one, and the last to land wins. It
  /// stays queued until the server answers, so the older place is needed only if the server refuses it. A
  /// finish is never dropped for one: a `/sync` carries none. Queued is asked first, since a place moves
  /// from queued to answered. An answered download counts too.
  private func isOvertakenByAStream(_ operation: OutboxOperationRecord) async -> Bool {
    guard operation.payloadIsFinished != true else { return false }
    if let listenedAt = await laterUnsentListening(than: operation, offlineOnly: false),
      await laterUnsentListening(than: operation, offlineOnly: true) != listenedAt
    {
      return true
    }
    let wasAnswered = try? await mediaProgressDAO.hasSentPlaceSinceAsync(
      operation, serverPlace: nil, serverIsFinished: false)
    return wasAnswered == true
  }

  private func laterUnsentListening(than operation: OutboxOperationRecord, offlineOnly: Bool) async -> Date? {
    guard let reachedAt = operation.reachedAt,
      let listenedAt = await unsentListening(for: operation, offlineOnly: offlineOnly), listenedAt > reachedAt
    else { return nil }
    return listenedAt
  }

  // MARK: - Which operations are judged

  /// Rows whose position may be hours old by the time they drain.
  static let automaticCoalescingKeyPrefixes = [
    OutboxStore.playbackFinishedCoalescingKeyPrefix,
    OutboxStore.sessionlessProgressCoalescingKey,
    OutboxStore.sessionGoneCoalescingKeyPrefix,
    OutboxStore.resolutionCoalescingKeyPrefix,
    OutboxStore.localSessionProgressCoalescingKey,
  ]

  static func isAutomaticProgress(_ operation: OutboxOperationRecord) -> Bool {
    operation.operationKind == OutboxOperationKind.progress.rawValue
      && automaticCoalescingKeyPrefixes.contains(where: { operation.coalescingKey.hasPrefix($0) })
  }

  /// A place no one chose, listening or reading, reached more than `staleWriteThreshold` ago on the
  /// device clock, or at an unknown time (a row from before v113). An explicit operation is never stale.
  static func isStale(_ operation: OutboxOperationRecord, now: Date) -> Bool {
    // Ebook positions are always automatic; reset and shared finish are separate kinds.
    let ebookPosition =
      operation.operationKind == OutboxOperationKind.ebookPosition.rawValue
      && operation.coalescingKey.hasPrefix(OutboxStore.ebookPositionCoalescingKeyPrefix)
    guard isAutomaticProgress(operation) || ebookPosition else { return false }
    guard let reachedAt = operation.reachedAt else { return true }
    return now.timeIntervalSince(reachedAt) > staleWriteThreshold
  }

  // MARK: - Giving a new row its time

  /// The server ignores the sent time on the PATCH that makes a row, so it needs a second. One lost
  /// reply is allowed for, because either may have landed anyway: a later retry would find a finished
  /// row stamped on arrival and could not tell it from another device's.
  func patchUntilTheTimeCounts(_ send: () async throws -> Void) async throws {
    var (answered, mayFail) = (0, true)
    while answered < 2 {
      do {
        try await send()
        answered += 1
      } catch  where mayFail && Self.mayHaveLanded(error) {
        mayFail = false
      }
    }
  }

  /// No answer, or a gateway's answer for a server it had already passed the request to. A dropped
  /// connection arrives as the transport's own error, not an `APIError`.
  private static func mayHaveLanded(_ error: any Error) -> Bool {
    if error is CancellationError { return false }
    guard let error = error as? APIError else { return true }
    return [.transport, .serverFailure(statusCode: 502), .serverFailure(statusCode: 504)].contains(error)
  }
}
