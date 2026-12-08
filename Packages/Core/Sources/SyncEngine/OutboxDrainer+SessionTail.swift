import ABSApi
import Foundation
import Persistence

extension OutboxDrainer {
  // MARK: - Stale online-session tail (PSW.11)

  /// How long after its last activity a queued write stops being live, on the device
  /// clock at both ends. Longer than a normal drain delay online, far shorter than an offline gap.
  static let staleWriteThreshold: TimeInterval = 120

  /// Converts `head`'s session to a `sessionTailUpload` row when `head` is an online session's
  /// `/sync` or `/close` and the session's last activity is stale. Returns whether it converted,
  /// in which case the caller re-reads the queue head.
  func convertStaleSessionTailIfNeeded(_ head: OutboxOperationRecord, now: Date) async -> Bool {
    guard
      head.operationKind == OutboxOperationKind.sessionSync.rawValue
        || head.operationKind == OutboxOperationKind.sessionClose.rawValue,
      let sessionId = head.playbackSessionId,
      let session = try? await sessionStore.fetchSessionAsync(id: sessionId),
      session.serverSessionId != nil,
      let lastActivityAt = session.lastActivityAt,
      now.timeIntervalSince(lastActivityAt) > Self.staleWriteThreshold,
      PlaybackSessionStore.hasUnacknowledgedActivity(session)
    else { return false }
    return (try? await sessionStore.convertStaleSessionTail(sessionId: sessionId)) ?? false
  }

  /// Phase `close`: a body-less `/close`, which saves the server's in-memory session without
  /// writing progress. Phase `upload` (persisted first, so a crash resumes there): the session
  /// through `local-all` under the server's own id, with its whole listening total and its last
  /// activity as `updatedAt`. The close must come first, or the server's save of its in-memory
  /// session would overwrite the uploaded listening.
  func sendSessionTail(
    _ operation: OutboxOperationRecord
  ) async -> OutboxAcknowledgementPolicy.AttemptOutcome {
    guard let operationId = operation.id, let sessionId = operation.playbackSessionId,
      let currentTime = operation.payloadCurrentTime,
      let listened = operation.payloadAccumulatedDeltaSeconds
    else { return .localReferenceGone(reason: "malformedPayload") }
    let session: PlaybackSessionRecord?
    let material: PlaybackSessionStore.LocalSessionUploadMaterial?
    do {
      session = try await sessionStore.fetchSessionAsync(id: sessionId)
      material = try await sessionStore.fetchLocalSessionUploadMaterialAsync(sessionId: sessionId)
    } catch {
      return .decodeAmbiguous
    }
    guard let session, let material, let serverSessionId = session.serverSessionId else {
      return .ordinarySuccess
    }

    if operation.sessionTailPhase == .close {
      do {
        try await absClient.closePlaybackSession(account: account, sessionID: serverSessionId)
      } catch is CancellationError {
        return .cancelled
      } catch let apiError as APIError where apiError == .notFound {
        // Already dropped by the server; the upload below still records the tail.
      } catch let apiError as APIError {
        return .apiFailure(apiError)
      } catch {
        return .apiFailure(.transport)
      }
      do {
        try await sessionStore.markSessionTailClosed(operationId: operationId)
      } catch {
        return .decodeAmbiguous
      }
    }

    let observedServerOffset = (try? observedServerTime.fetchOffset(accountId: accountId)) ?? nil
    let clamped = clampSyncTimestamps(
      startedAt: material.startedAt, updatedAt: operation.reachedAt ?? material.updatedAt,
      now: Date(), observedServerOffset: observedServerOffset)
    // No `startTime`: an online session has none locally, and the server keeps the one its
    // `/play` recorded when the row already exists.
    let upload = LocalPlaybackSession(
      id: serverSessionId, libraryItemID: material.itemServerId,
      episodeID: material.episodeServerId, duration: operation.payloadDurationSeconds,
      currentTime: currentTime, timeListening: listened,
      startedAt: clamped.startedAt, updatedAt: clamped.updatedAt)
    return await sendOneLocalSession(upload, operation: operation)
  }

  /// Deletes the operation and the session, then offers a replacement session to a player still
  /// using it. The session has left `.active` by then, so the replacement never tries to close it.
  func acknowledgeSessionTail(_ operation: OutboxOperationRecord) async -> Bool {
    guard let operationId = operation.id else { return false }
    let progressNotSynced = progressNotSyncedOperationIDs.remove(operationId) != nil
    guard let sessionId = operation.playbackSessionId else {
      return (try? await outboxStore.acknowledgeAsync(operationId: operationId) { _ in }) != nil
    }
    do {
      let gone = try await sessionStore.acknowledgeSessionTail(
        operationId: operationId, sessionId: sessionId, progressNotSynced: progressNotSynced)
      if let gone {
        await notifySessionGoneRecovery(gone.itemServerId, gone.episodeServerId)
      }
      return true
    } catch {
      return false
    }
  }
}
