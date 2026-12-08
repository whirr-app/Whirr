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
    _ operation: OutboxOperationRecord
  ) async -> OutboxAcknowledgementPolicy.AttemptOutcome {
    guard let ebookProgress = operation.payloadEbookProgress, ebookProgress.isFinite else {
      return .decodeAmbiguous
    }
    let update = ProgressUpdate(
      ebookProgress: ebookProgress,
      ebookLocation: Self.genuineEPUBCFI(operation.payloadEbookLocation))
    do {
      try await absClient.updateProgress(
        account: account,
        libraryItemID: operation.entityKey,
        episodeID: nil,
        update: update)
      return .ordinarySuccess
    } catch is CancellationError {
      return .cancelled
    } catch let apiError as APIError {
      return .apiFailure(apiError)
    } catch {
      return .apiFailure(.transport)
    }
  }

  /// API-CONVENTIONS rule 11: resetting an ebook clears its ebook fraction and shared finished
  /// flag without writing `currentTime`, which may belong to the audio side of a mixed-format book.
  func sendEbookReset(
    _ operation: OutboxOperationRecord
  ) async -> OutboxAcknowledgementPolicy.AttemptOutcome {
    let update = ProgressUpdate(isFinished: false, ebookProgress: 0)
    do {
      try await absClient.updateProgress(
        account: account,
        libraryItemID: operation.entityKey,
        episodeID: nil,
        update: update)
      return .ordinarySuccess
    } catch is CancellationError {
      return .cancelled
    } catch let apiError as APIError {
      return .apiFailure(apiError)
    } catch {
      return .apiFailure(.transport)
    }
  }

  /// Shared finish is its own one-shot PATCH. The payload is fixed to `{isFinished:true}`, with no
  /// reset branch and no position/audio field to serialise by accident.
  func sendSharedFinish(
    _ operation: OutboxOperationRecord
  ) async -> OutboxAcknowledgementPolicy.AttemptOutcome {
    let update = ProgressUpdate(isFinished: true)
    do {
      try await absClient.updateProgress(
        account: account,
        libraryItemID: operation.entityKey,
        episodeID: nil,
        update: update)
      return .ordinarySuccess
    } catch is CancellationError {
      return .cancelled
    } catch let apiError as APIError {
      return .apiFailure(apiError)
    } catch {
      return .apiFailure(.transport)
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

    do {
      try await absClient.updateProgress(
        account: account,
        libraryItemID: operation.entityKey,
        episodeID: episodeServerID,
        update: ProgressUpdate(hideFromContinueListening: hideFromContinueListening))
      return .ordinarySuccess
    } catch is CancellationError {
      return .cancelled
    } catch let apiError as APIError {
      return .apiFailure(apiError)
    } catch {
      return .apiFailure(.transport)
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

    var lastUpdate: Date?
    if Self.needsPreflight(operation, now: now) {
      switch await preflightStaleProgress(operation, episodeServerID: episodeServerID) {
      case .send(let stamp): lastUpdate = stamp
      case .superseded: return .ordinarySuccess
      case .failed(let outcome): return outcome
      }
    }
    let update = ProgressUpdate(
      currentTime: operation.payloadCurrentTime,
      progress: Self.progressFraction(
        currentTime: operation.payloadCurrentTime, duration: durationSeconds),
      isFinished: operation.payloadIsFinished,
      lastUpdate: lastUpdate
    )
    do {
      try await absClient.updateProgress(
        account: account,
        libraryItemID: operation.entityKey,
        episodeID: episodeServerID,
        update: update
      )
      return .ordinarySuccess
    } catch is CancellationError {
      return .cancelled
    } catch let apiError as APIError {
      return .apiFailure(apiError)
    } catch {
      return .apiFailure(.transport)
    }
  }

  /// Audiobookshelf stores `currentTime` and `progress` independently. Its web UI reads the
  /// fraction for percentage/chapter projections, so both values must move together.
  private static func progressFraction(currentTime: Double?, duration: Double?) -> Double? {
    guard let currentTime, currentTime.isFinite, let duration, duration.isFinite, duration > 0 else {
      return nil
    }
    return min(max(currentTime / duration, 0), 1)
  }

  // MARK: - Stale-row preflight (PSW.3)

  enum ProgressPreflight {
    /// Send, stamped with when the write was reached.
    case send(lastUpdate: Date?)
    /// The server already holds a newer write: send nothing, and acknowledge so the row goes and
    /// the next pull applies the server's value.
    case superseded
    case failed(OutboxAcknowledgementPolicy.AttemptOutcome)
  }

  /// Automatic rows whose position may be hours old by the time they drain. Explicit user
  /// operations are never preflighted: a deliberate action overrides by intent.
  static let preflightedCoalescingKeyPrefixes = [
    OutboxStore.playbackFinishedCoalescingKeyPrefix,
    OutboxStore.sessionlessProgressCoalescingKey,
    OutboxStore.sessionGoneCoalescingKeyPrefix,
    OutboxStore.resolutionCoalescingKeyPrefix,
    OutboxStore.localSessionProgressCoalescingKey,
  ]

  /// A preflighted kind of row reached more than `staleWriteThreshold` ago on the device clock,
  /// or at an unknown time (a row from before v113).
  static func needsPreflight(_ operation: OutboxOperationRecord, now: Date) -> Bool {
    guard operation.operationKind == OutboxOperationKind.progress.rawValue,
      preflightedCoalescingKeyPrefixes.contains(where: { operation.coalescingKey.hasPrefix($0) })
    else { return false }
    guard let reachedAt = operation.reachedAt else { return true }
    return now.timeIntervalSince(reachedAt) > staleWriteThreshold
  }

  /// GETs the one server row. The PATCH would overwrite it unconditionally and stamp it on
  /// arrival, so it is sent only when the server has nothing newer than this write's clamped
  /// reached-at. A row with no reached-at (queued before v113) is sent only where the server has
  /// no stamped row: its age is unknown, and rewinding is the failure this guards against.
  func preflightStaleProgress(
    _ operation: OutboxOperationRecord, episodeServerID: String?
  ) async -> ProgressPreflight {
    let server: MediaProgress?
    do {
      server = try await absClient.fetchMediaProgress(
        account: account, libraryItemID: operation.entityKey, episodeID: episodeServerID)
    } catch is CancellationError {
      return .failed(.cancelled)
    } catch let apiError as APIError {
      return .failed(.apiFailure(apiError))
    } catch {
      return .failed(.apiFailure(.transport))
    }
    if operation.coalescingKey.hasPrefix(OutboxStore.playbackFinishedCoalescingKeyPrefix),
      server?.isFinished == true
    {
      return .superseded
    }
    let observedServerOffset = (try? observedServerTime.fetchOffset(accountId: accountId)) ?? nil
    let reachedAt = operation.reachedAt.map {
      clampSyncTimestamps(
        startedAt: $0, updatedAt: $0, now: Date(), observedServerOffset: observedServerOffset
      ).updatedAt
    }
    guard let server, let serverStamp = server.lastUpdate else { return .send(lastUpdate: reachedAt) }
    guard let reachedAt else { return .superseded }
    return serverStamp > reachedAt ? .superseded : .send(lastUpdate: reachedAt)
  }
}
