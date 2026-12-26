import ABSApi
import Foundation
import Persistence

extension OutboxDrainer {
  enum ProgressScopeResolution {
    case resolved(episodeServerID: String?, durationSeconds: Double?)
    case decodeAmbiguous
    case localReferenceGone
  }

  /// Resolves the item/episode scope shared by all progress PATCHes. An episode operation's
  /// `entityKey` is the show's server id, so the local episode row must be resolved at send time.
  /// Not `private`: `OutboxDrainer+ProgressReset.swift` shares this scoping rule for its own
  /// GET/DELETE/PATCH legs.
  func resolveProgressScope(
    _ operation: OutboxOperationRecord
  ) -> ProgressScopeResolution {
    if let episodeRowID = operation.podcastEpisodeId {
      let episode: PodcastEpisodeRecord?
      do {
        episode = try podcastEpisodes.fetchOne(id: episodeRowID)
      } catch {
        // The store could not answer (`SQLITE_BUSY`, a read error). That says nothing about
        // whether the episode exists, and a later attempt may answer. Decode/protocol ambiguity
        // retains the row and stops the drain: never a dead-letter, never a mis-scoped send.
        return .decodeAmbiguous
      }
      // Read succeeded and the episode row is gone. Every production route that removes one
      // cascades this operation away with it (`podcastEpisodeId ... ON DELETE CASCADE`), so the
      // store is already inconsistent. Unlike the read failure above, a later pass cannot change
      // this, and retaining would halt this show's queue on the row forever. A soft-deleted
      // episode is unaffected: `fetchOne(id:)` resolves it by primary key with no such filter.
      guard let episode else { return .localReferenceGone }
      return .resolved(
        episodeServerID: episode.serverEpisodeId, durationSeconds: episode.durationSeconds)
    }
    return .resolved(
      episodeServerID: nil,
      durationSeconds: try? items.fetchOne(
        accountId: accountId, serverItemId: operation.entityKey)?.durationSeconds)
  }

  /// API-CONVENTIONS rule 11: ebook position is a field-scoped PATCH. The no-CFI case produces
  /// only `ebookProgress`; a CFI crosses the boundary only after the same structural gate
  /// ReaderCore uses for an EPUB CFI. No `currentTime`, `id`, or shared finish flag can enter this
  /// body because the operation has its own payload columns.
  func sendEbookPosition(
    _ operation: OutboxOperationRecord, now: Date, acknowledgedAt: inout Date
  ) async -> OutboxAcknowledgementPolicy.AttemptOutcome {
    guard let ebookProgress = operation.payloadEbookProgress, ebookProgress.isFinite else {
      return .decodeAmbiguous
    }
    // An automatic position can be hours old by the time it drains, and the PATCH would overwrite
    // the server's ebook progress unconditionally. A superseded row is deleted without applying
    // its value locally, as an audio row is: the next pull adopts the server's place.
    //
    // It also stamps the row that this device's own listening shares, so later listening waiting
    // behind it needs the same look at the server first.
    var lastUpdate: Date?
    var createsRow = false
    let listenedAt = await unsentListening(for: operation)
    let isStale = Self.isStale(operation, now: now)
    if isStale || listenedAt != nil {
      switch await readingDispatch(operation, isStale: isStale, listenedAt: listenedAt) {
      case .send(let stamp, let isFirstWrite): (lastUpdate, createsRow) = (stamp, isFirstWrite)
      case .superseded:
        guard let operationId = operation.id,
          (try? await outboxStore.acknowledgeAsync(operationId: operationId) { _ in }) != nil
        else { return .decodeAmbiguous }
        return .ordinarySuccess
      case .failed(let outcome): return outcome
      }
    }
    let update = ProgressUpdate(
      ebookProgress: ebookProgress,
      ebookLocation: Self.genuineEPUBCFI(operation.payloadEbookLocation),
      lastUpdate: lastUpdate)
    let outcome = await outcomeOfRequests {
      // A new row ignores `lastUpdate` and is stamped on arrival; an existing one takes it.
      for _ in 0..<(createsRow ? 2 : 1) {
        try await absClient.updateProgress(
          account: account, libraryItemID: operation.entityKey, episodeID: nil, update: update)
      }
    }
    if case .ordinarySuccess = outcome, let lastUpdate { acknowledgedAt = lastUpdate }
    return outcome
  }

  /// API-CONVENTIONS rule 11: resetting an ebook clears its ebook fraction and shared finished
  /// flag without writing `currentTime`, which may belong to the audio side of a mixed-format book.
  func sendEbookReset(
    _ operation: OutboxOperationRecord
  ) async -> OutboxAcknowledgementPolicy.AttemptOutcome {
    let update = ProgressUpdate(isFinished: false, ebookProgress: 0)
    return await outcomeOfRequests {
      try await absClient.updateProgress(
        account: account,
        libraryItemID: operation.entityKey,
        episodeID: nil,
        update: update)
    }
  }

  /// Shared finish is its own one-shot PATCH. The payload is fixed to `{isFinished:true}`, with no
  /// reset branch and no position/audio field to serialise by accident.
  func sendSharedFinish(
    _ operation: OutboxOperationRecord
  ) async -> OutboxAcknowledgementPolicy.AttemptOutcome {
    let update = ProgressUpdate(isFinished: true)
    return await outcomeOfRequests {
      try await absClient.updateProgress(
        account: account,
        libraryItemID: operation.entityKey,
        episodeID: nil,
        update: update)
    }
  }

  /// Sends the visibility field alone. In particular, do not include `currentTime`: the server
  /// clears this flag when a progress position is included in the same PATCH.
  func sendContinueListeningVisibility(
    _ operation: OutboxOperationRecord
  ) async -> OutboxAcknowledgementPolicy.AttemptOutcome {
    guard let hideFromContinueListening = operation.payloadHideFromContinueListening else {
      return .decodeAmbiguous
    }
    let episodeServerID: String?
    switch resolveProgressScope(operation) {
    case .resolved(let resolvedEpisodeServerID, _):
      episodeServerID = resolvedEpisodeServerID
    case .decodeAmbiguous:
      return .decodeAmbiguous
    case .localReferenceGone:
      return .localReferenceGone(reason: "episodeRowMissing")
    }

    return await outcomeOfRequests {
      try await absClient.updateProgress(
        account: account,
        libraryItemID: operation.entityKey,
        episodeID: episodeServerID,
        update: ProgressUpdate(hideFromContinueListening: hideFromContinueListening))
    }
  }

  private static func genuineEPUBCFI(_ value: String?) -> String? {
    guard let value,
      value.utf8.isEmpty == false,
      value.utf8.count <= 16 * 1024,
      value.hasPrefix("epubcfi("),
      value.hasSuffix(")")
    else { return nil }
    let bodyStart = value.index(value.startIndex, offsetBy: "epubcfi(".count)
    let bodyEnd = value.index(before: value.endIndex)
    let body = value[bodyStart..<bodyEnd]
    guard body.isEmpty == false,
      body.first == "/",
      body.unicodeScalars.contains(where: { (48...57).contains($0.value) }),
      body.unicodeScalars.allSatisfy({ $0.properties.isWhitespace == false && $0.value >= 0x20 })
    else { return nil }
    return value
  }

  /// An episode-scoped row must reach `/api/me/progress/{itemId}/{episodeId}`: `entityKey` is the
  /// show's server item id, so the item-level route would lose the episode's position and write a
  /// bogus show-level row the next `/api/me` pull would ingest.
  ///
  /// `podcastEpisodeId` is a local row id, resolved to the server id at send time, not enqueue: a
  /// queued row can outlive several library pulls.
  func sendProgress(
    _ operation: OutboxOperationRecord, now: Date
  ) async -> OutboxAcknowledgementPolicy.AttemptOutcome {
    let episodeServerID: String?
    let durationSeconds: Double?
    switch resolveProgressScope(operation) {
    case .resolved(let resolvedEpisodeServerID, let resolvedDurationSeconds):
      episodeServerID = resolvedEpisodeServerID
      durationSeconds = resolvedDurationSeconds
    case .decodeAmbiguous:
      return .decodeAmbiguous
    case .localReferenceGone:
      return .localReferenceGone(reason: "episodeRowMissing")
    }

    let lastUpdate: Date?
    let createsRow: Bool
    switch await placeDispatch(operation, episodeServerID: episodeServerID, now: now) {
    case .send(let stamp, let creates): (lastUpdate, createsRow) = (stamp, creates)
    case .superseded: return .ordinarySuccess
    case .failed(let outcome): return outcome
    }
    let update = Self.progressUpdate(for: operation, duration: durationSeconds, lastUpdate: lastUpdate)
    func send() async throws {
      try await absClient.updateProgress(
        account: account, libraryItemID: operation.entityKey, episodeID: episodeServerID, update: update)
    }
    return await outcomeOfRequests {
      if createsRow { try await patchUntilTheTimeCounts(send) } else { try await send() }
    }
  }

  private static func progressUpdate(
    for operation: OutboxOperationRecord, duration: Double?, lastUpdate: Date?
  ) -> ProgressUpdate {
    let position = operation.payloadCurrentTime
    guard operation.payloadIsFinished == true else {
      return ProgressUpdate(
        currentTime: position, progress: progressFraction(currentTime: position, duration: duration),
        isFinished: operation.payloadIsFinished, lastUpdate: lastUpdate)
    }
    // A finish at 0 has no known length, and any position would un-finish a row that has one.
    guard let position, position > 0 else {
      return ProgressUpdate(isFinished: true, lastUpdate: lastUpdate)
    }
    let end = finishDuration(position: position, duration: duration)
    return ProgressUpdate(
      currentTime: position, progress: progressFraction(currentTime: position, duration: end),
      isFinished: true, duration: end, lastUpdate: lastUpdate)
  }

  /// The length a finish is sent with. A PATCH that moves the position un-finishes a row with no
  /// length, or one whose end is 10 s or more away. A listed length can be longer than the audio, so
  /// a finish that far short of it was at the real end.
  private static func finishDuration(position: Double, duration: Double?) -> Double {
    guard let duration, duration.isFinite, duration > 0, duration - position < 10 else { return position }
    return duration
  }

  /// Audiobookshelf stores `currentTime` and `progress` independently. Its web UI reads the
  /// fraction for percentage/chapter projections, so both values must move together.
  private static func progressFraction(currentTime: Double?, duration: Double?) -> Double? {
    guard let currentTime, currentTime.isFinite, let duration, duration.isFinite, duration > 0 else {
      return nil
    }
    return min(max(currentTime / duration, 0), 1)
  }

  // MARK: - Requests

  enum ProgressRowFetch {
    case success(MediaProgress?)
    case failure(OutboxAcknowledgementPolicy.AttemptOutcome)
  }

  /// The server's row for a book or episode, `nil` when it has none.
  func fetchProgressRow(libraryItemID: String, episodeServerID: String?) async -> ProgressRowFetch {
    do {
      return .success(
        try await absClient.fetchMediaProgress(
          account: account, libraryItemID: libraryItemID, episodeID: episodeServerID))
    } catch {
      return .failure(Self.outcome(of: error))
    }
  }

  /// Runs requests whose replies carry nothing, and says how they went.
  func outcomeOfRequests(
    _ requests: () async throws -> Void
  ) async -> OutboxAcknowledgementPolicy.AttemptOutcome {
    do {
      try await requests()
      return .ordinarySuccess
    } catch {
      return Self.outcome(of: error)
    }
  }

  static func outcome(of error: any Error) -> OutboxAcknowledgementPolicy.AttemptOutcome {
    if error is CancellationError { return .cancelled }
    return .apiFailure(error as? APIError ?? .transport)
  }
}
