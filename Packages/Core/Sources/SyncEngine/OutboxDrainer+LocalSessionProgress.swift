import ABSApi
import Foundation
import Persistence

extension OutboxDrainer {
  // MARK: - In-progress local-session upload (PSW.2)

  /// Uploads an open local session through a one-session `local-all`, which the server checks
  /// newer-wins and which replaces the session's listening rather than adding to it, so the close
  /// upload later supersedes it. Rides the ordinary drain, so it keeps the triggers of the
  /// position mirror it replaced (rule 11a); the batch drain runs only at launch, foreground,
  /// offline close and refresh. Timestamps are clamped as the batch clamps them.
  func sendLocalSessionProgress(
    _ operation: OutboxOperationRecord
  ) async -> OutboxAcknowledgementPolicy.AttemptOutcome {
    guard let sessionId = operation.playbackSessionId,
      let currentTime = operation.payloadCurrentTime,
      let listened = operation.payloadAccumulatedDeltaSeconds
    else { return .localReferenceGone(reason: "malformedPayload") }
    let material: PlaybackSessionStore.LocalSessionUploadMaterial?
    do {
      material = try await sessionStore.fetchLocalSessionUploadMaterialAsync(sessionId: sessionId)
    } catch {
      return .decodeAmbiguous
    }
    // A session already gone has nothing to report; acknowledging deletes the row.
    guard let material, material.state == .active || material.state == .closedAwaitingUpload else {
      return .ordinarySuccess
    }
    let observedServerOffset = (try? observedServerTime.fetchOffset(accountId: accountId)) ?? nil
    let clamped = clampSyncTimestamps(
      startedAt: material.startedAt, updatedAt: operation.reachedAt ?? material.updatedAt,
      now: clock(), observedServerOffset: observedServerOffset)
    // Future skew beyond tolerance: drop this upload unsent. The close upload holds for
    // confirmation as it always has.
    guard clamped.exceedsFutureTolerance == false else {
      if let operationId = operation.id { droppedUnsentOperationIDs.insert(operationId) }
      return .ordinarySuccess
    }

    let session = LocalPlaybackSession(
      id: material.clientSessionId, libraryItemID: material.itemServerId,
      episodeID: material.episodeServerId, duration: operation.payloadDurationSeconds,
      startTime: material.startPosition, currentTime: currentTime, timeListening: listened,
      startedAt: clamped.startedAt, updatedAt: clamped.updatedAt)
    return await sendOneLocalSession(session, operation: operation)
  }

  /// Posts one session to `local-all` and maps the per-session result row for the ordinary
  /// acknowledgement policy. A `progressSynced: false` row is remembered for the acknowledgement.
  func sendOneLocalSession(
    _ session: LocalPlaybackSession, operation: OutboxOperationRecord
  ) async -> OutboxAcknowledgementPolicy.AttemptOutcome {
    do {
      let result = try await absClient.syncLocalSessions(account: account, sessions: [session])
      if let operationId = operation.id, result.progressNotSynced.contains(session.id) {
        progressNotSyncedOperationIDs.insert(operationId)
      }
      return .batchResult(
        rows: [
          OutboxAcknowledgementPolicy.BatchResultRow(
            id: session.id, success: result.acknowledged.contains(session.id))
        ],
        expectedID: session.id)
    } catch is CancellationError {
      return .cancelled
    } catch let apiError as APIError where apiError == .ambiguousLocalSessionResponse {
      return .decodeAmbiguous
    } catch let apiError as APIError {
      return .apiFailure(apiError)
    } catch {
      return .apiFailure(.transport)
    }
  }

  func acknowledgeLocalSessionProgress(_ operation: OutboxOperationRecord) async -> Bool {
    guard let operationId = operation.id else { return false }
    let progressNotSynced = progressNotSyncedOperationIDs.remove(operationId) != nil
    let wasSent = droppedUnsentOperationIDs.remove(operationId) == nil
    do {
      if wasSent, let sessionId = operation.playbackSessionId {
        let isFirst = try await sessionStore.acknowledgeLocalSessionProgress(
          operationId: operationId, sessionId: sessionId, progressNotSynced: progressNotSynced)
        if isFirst { releasedLocalUploads = true }
      } else {
        try await outboxStore.acknowledgeAsync(operationId: operationId) { _ in }
      }
      return true
    } catch {
      return false
    }
  }
}
