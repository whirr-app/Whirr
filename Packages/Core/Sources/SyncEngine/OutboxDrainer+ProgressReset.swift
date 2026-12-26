import ABSApi
import Foundation
import Persistence

/// Sends a `progressReset` operation's currently-persisted phase, one network step at a time,
/// persisting the next phase before it is attempted so a crash or retry resumes rather than
/// repeats a step that already landed.
///
/// A reset deletes only the row it observed first (X). A resumed attempt that finds X changed, a
/// different row, or a gap it cannot account for holds the operation for the user
/// (`heldForReview`) rather than delete or overwrite what may be another device's newer progress.
extension OutboxDrainer {
  /// One attempt at whichever phase the operation is currently in. The phase is read fresh from
  /// the record on every call, never cached, so a resumed row (after a crash, a backoff wait, or a
  /// fresh `OutboxDrainer` instance) continues from what was last durably persisted.
  func sendProgressReset(
    _ operation: OutboxOperationRecord
  ) async -> OutboxAcknowledgementPolicy.AttemptOutcome {
    guard let operationId = operation.id else { return .decodeAmbiguous }
    guard let medium = operation.progressResetMedium else {
      // A `progressReset` row with no recorded medium cannot be sent to either leg, and a retry
      // cannot supply one. The payload is wrong.
      return .localReferenceGone(reason: "progressResetMediumMissing")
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

    switch operation.progressResetPhase {
    case .resolve:
      return await sendProgressResetResolve(
        operationId: operationId, medium: medium, resetAt: operation.reachedAt,
        libraryItemID: operation.entityKey, episodeServerID: episodeServerID)
    case .delete:
      return await resumeProgressResetDelete(
        operation, operationId: operationId, medium: medium, episodeServerID: episodeServerID)
    case .restore:
      return await resumeProgressResetRestore(
        operation, medium: medium, episodeServerID: episodeServerID)
    }
  }

  /// A delete resumed by a later attempt. Only X, unchanged since it was observed, may still be
  /// deleted. An empty server is fine when there is nothing to restore; with something to
  /// restore it may be another device's later reset, so the user decides. Rows queued before the
  /// baseline was recorded have no X, so any surviving row holds.
  private func resumeProgressResetDelete(
    _ operation: OutboxOperationRecord, operationId: Int64, medium: ProgressResetMedium,
    episodeServerID: String?
  ) async -> OutboxAcknowledgementPolicy.AttemptOutcome {
    let capture = operation.progressResetCapture
    switch await fetchProgressRow(libraryItemID: operation.entityKey, episodeServerID: episodeServerID) {
    case .failure(let outcome):
      return outcome
    case .success(nil):
      return Self.restoreUpdate(medium: medium, capture: capture) == nil ? .ordinarySuccess : .heldForReview
    case .success(let row?):
      guard let baselineID = operation.resetBaselineId, row.serverProgressID == baselineID,
        Self.epochMilliseconds(row.lastUpdate) == operation.resetBaselineLastUpdate
      else { return .heldForReview }
      return await sendProgressResetDelete(
        operationId: operationId, medium: medium, resetAt: operation.reachedAt, capture: capture,
        baselineID: baselineID, knownRow: row, libraryItemID: operation.entityKey,
        episodeServerID: episodeServerID)
    }
  }

  /// A restore resumed by a later attempt: this device saw X gone, but the PATCH's outcome is
  /// unknown. An empty server means it never landed, so it is sent. A row holding exactly the
  /// captured position is that PATCH having landed; any other row is held.
  private func resumeProgressResetRestore(
    _ operation: OutboxOperationRecord, medium: ProgressResetMedium, episodeServerID: String?
  ) async -> OutboxAcknowledgementPolicy.AttemptOutcome {
    let capture = operation.progressResetCapture
    guard Self.restoreUpdate(medium: medium, capture: capture) != nil else { return .ordinarySuccess }
    switch await fetchProgressRow(libraryItemID: operation.entityKey, episodeServerID: episodeServerID) {
    case .failure(let outcome):
      return outcome
    case .success(nil):
      return await sendProgressResetRestore(
        medium: medium, capture: capture,
        placedAt: restoredPlaceTime(
          medium: medium, resetAt: operation.reachedAt, deletedRow: operation.resetBaselineLastUpdate),
        libraryItemID: operation.entityKey, episodeServerID: episodeServerID)
    case .success(let row?):
      guard Self.holdsRestoredCapture(row, medium: medium, capture: capture) else { return .heldForReview }
      // The PATCH that gives the restored place its time may be the one that was lost. A row another
      // device has since used for the format that was reset keeps the time it has.
      guard Self.holdsOnlyRestoredPlace(row, medium: medium) else { return .ordinarySuccess }
      return await stampRestoredPlace(
        medium: medium, capture: capture,
        placedAt: restoredPlaceTime(
          medium: medium, resetAt: operation.reachedAt, deletedRow: operation.resetBaselineLastUpdate),
        libraryItemID: operation.entityKey, episodeServerID: episodeServerID)
    }
  }

  /// Resolve: `GET` the row. A 404 means there is nothing to reset, so it is an ordinary success
  /// with no capture and no `DELETE`. Otherwise capture the server's current value of the medium
  /// that must survive, from this same response, before anything is deleted: a stale device's local
  /// row must never be the source of a value that could regress a newer write another device made
  /// to the other medium.
  private func sendProgressResetResolve(
    operationId: Int64, medium: ProgressResetMedium, resetAt: Date?, libraryItemID: String,
    episodeServerID: String?
  ) async -> OutboxAcknowledgementPolicy.AttemptOutcome {
    switch await fetchProgressRow(libraryItemID: libraryItemID, episodeServerID: episodeServerID) {
    case .failure(let outcome):
      return outcome
    case .success(nil):
      return .ordinarySuccess
    case .success(let row?):
      guard let baselineID = row.serverProgressID, baselineID.isEmpty == false else {
        return .localReferenceGone(reason: "progressResetMissingRowId")
      }
      let capture = Self.capture(forMedium: medium, from: row)
      do {
        try await outboxStore.recordProgressResetCaptureAsync(
          operationId: operationId, capture: capture, baselineId: baselineID,
          baselineLastUpdate: Self.epochMilliseconds(row.lastUpdate))
      } catch {
        // The store could not durably record the capture. Retry the whole attempt rather than
        // `DELETE` on the strength of a capture that never persisted.
        return .apiFailure(.transport)
      }
      return await sendProgressResetDelete(
        operationId: operationId, medium: medium, resetAt: resetAt, capture: capture, baselineID: baselineID,
        knownRow: row, libraryItemID: libraryItemID, episodeServerID: episodeServerID)
    }
  }

  /// Delete: delete X, then re-`GET` to confirm nothing is left. `alreadyGone` (a 404 on the
  /// `DELETE`) counts as done, like an empty follow-up `GET`. A different row in the follow-up
  /// (a duplicate, or another device writing) is held, never deleted. X itself surviving is
  /// retried, bounded at three `DELETE`s per attempt (`knownRow` counts as the first); past that
  /// it is treated as gone for good (`localReferenceGone`), not retained forever.
  private func sendProgressResetDelete(
    operationId: Int64, medium: ProgressResetMedium, resetAt: Date?, capture: ProgressResetCapture,
    baselineID: String, knownRow: MediaProgress, libraryItemID: String, episodeServerID: String?
  ) async -> OutboxAcknowledgementPolicy.AttemptOutcome {
    var row: MediaProgress? = knownRow
    var deleteCount = 0
    while let currentRow = row {
      guard currentRow.serverProgressID == baselineID else { return .heldForReview }
      guard deleteCount < 3 else {
        return .localReferenceGone(reason: "progressResetRowPersists")
      }
      do {
        _ = try await absClient.deleteMediaProgress(account: account, progressID: baselineID)
      } catch {
        return Self.outcome(of: error)
      }
      deleteCount += 1
      switch await fetchProgressRow(libraryItemID: libraryItemID, episodeServerID: episodeServerID) {
      case .failure(let outcome): return outcome
      case .success(let fetched): row = fetched
      }
    }

    do {
      try await outboxStore.advanceProgressResetToRestoreAsync(operationId: operationId)
    } catch {
      // Not yet durable: the next attempt re-enters at `.delete` and repeats only the idempotent
      // confirming `GET`, never a further `DELETE`.
      return .apiFailure(.transport)
    }
    return await sendProgressResetRestore(
      medium: medium, capture: capture,
      placedAt: restoredPlaceTime(
        medium: medium, resetAt: resetAt, deletedRow: Self.epochMilliseconds(knownRow.lastUpdate)),
      libraryItemID: libraryItemID, episodeServerID: episodeServerID)
  }

  /// Restore: restores the captured medium only if it was non-trivial. A mixed-format item's other
  /// medium must reappear at the server's value, but an untouched-medium reset must not recreate a
  /// row at 0/empty just to carry it. The PATCH is field-scoped to the captured fields: never `id`,
  /// never the reset medium's own fields, and never `isFinished` (the deleted row's finish flag was
  /// already cleared locally and the restored row is new and defaults unfinished).
  private func sendProgressResetRestore(
    medium: ProgressResetMedium, capture: ProgressResetCapture, placedAt: Date?, libraryItemID: String,
    episodeServerID: String?
  ) async -> OutboxAcknowledgementPolicy.AttemptOutcome {
    let restored = await patchRestoredPlace(
      medium: medium, capture: capture, lastUpdate: nil, libraryItemID: libraryItemID,
      episodeServerID: episodeServerID)
    guard case .ordinarySuccess = restored else { return restored }
    return await stampRestoredPlace(
      medium: medium, capture: capture, placedAt: placedAt, libraryItemID: libraryItemID,
      episodeServerID: episodeServerID)
  }

  /// The time for the row a reset leaves. An ebook reset must not affect the audiobook, so the listening
  /// place keeps the deleted row's time and no unsent listening is refused because of the reset. The cost
  /// is that a page another device reached before the reset, and sends after it, can bring the page back.
  /// An audio reset takes the time the user asked for it, so that listening from before then still loses,
  /// or the deleted row's if that is later. `nil` when neither is known.
  private func restoredPlaceTime(medium: ProgressResetMedium, resetAt: Date?, deletedRow: Int64?) -> Date? {
    let deletedRowTime = deletedRow.map { Date(timeIntervalSince1970: Double($0) / 1000) }
    if medium == .ebook, let deletedRowTime { return deletedRowTime }
    return clamped(resetAt).map { max($0, deletedRowTime ?? $0) }
  }

  /// The server stamped the new row on arrival, ignoring any `lastUpdate`, so it would refuse as older
  /// what this or any other device did after the reset and has yet to send. The PATCH is repeated with
  /// the time the row should have (`restoredPlaceTime`).
  private func stampRestoredPlace(
    medium: ProgressResetMedium, capture: ProgressResetCapture, placedAt: Date?, libraryItemID: String,
    episodeServerID: String?
  ) async -> OutboxAcknowledgementPolicy.AttemptOutcome {
    guard let placedAt, episodeServerID == nil else { return .ordinarySuccess }
    return await patchRestoredPlace(
      medium: medium, capture: capture, lastUpdate: placedAt,
      libraryItemID: libraryItemID, episodeServerID: episodeServerID)
  }

  private func patchRestoredPlace(
    medium: ProgressResetMedium, capture: ProgressResetCapture, lastUpdate: Date?, libraryItemID: String,
    episodeServerID: String?
  ) async -> OutboxAcknowledgementPolicy.AttemptOutcome {
    guard var update = Self.restoreUpdate(medium: medium, capture: capture) else {
      return .ordinarySuccess
    }
    update.lastUpdate = lastUpdate
    return await outcomeOfRequests {
      try await absClient.updateProgress(
        account: account, libraryItemID: libraryItemID, episodeID: episodeServerID, update: update,
        forReset: true)
    }
  }

  /// The server's value of the medium a reset must not disturb, read from the row this device's
  /// `GET` just observed, never from the local row.
  private static func capture(forMedium medium: ProgressResetMedium, from row: MediaProgress) -> ProgressResetCapture {
    switch medium {
    case .audio:
      return ProgressResetCapture(ebookProgress: row.ebookProgress, ebookLocation: row.ebookLocation)
    case .ebook:
      return ProgressResetCapture(currentTime: row.currentTime, progress: row.progress)
    }
  }

  /// Whether `row` carries exactly the position a restore PATCH would have written.
  private static func holdsRestoredCapture(
    _ row: MediaProgress, medium: ProgressResetMedium, capture: ProgressResetCapture
  ) -> Bool {
    switch medium {
    case .audio:
      return row.ebookProgress == capture.ebookProgress && row.ebookLocation == capture.ebookLocation
    case .ebook:
      return row.currentTime == capture.currentTime
    }
  }

  /// Whether the format that was reset still has no place in `row`.
  private static func holdsOnlyRestoredPlace(_ row: MediaProgress, medium: ProgressResetMedium) -> Bool {
    guard row.isFinished == false else { return false }
    return switch medium {
    case .audio: (row.currentTime ?? 0) <= 0
    case .ebook: (row.ebookProgress ?? 0) <= 0 && row.ebookLocation?.isEmpty != false
    }
  }

  private static func epochMilliseconds(_ date: Date?) -> Int64? {
    date.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) }
  }

  /// `nil` when the captured medium was trivial (0 / empty), so no restore PATCH is sent at all.
  static func restoreUpdate(medium: ProgressResetMedium, capture: ProgressResetCapture) -> ProgressUpdate? {
    switch medium {
    case .audio:
      let hasLocation = capture.ebookLocation?.isEmpty == false
      guard (capture.ebookProgress ?? 0) > 0 || hasLocation else { return nil }
      return ProgressUpdate(ebookProgress: capture.ebookProgress, ebookLocation: capture.ebookLocation)
    case .ebook:
      guard let currentTime = capture.currentTime, currentTime > 0 else { return nil }
      return ProgressUpdate(currentTime: currentTime, progress: capture.progress)
    }
  }
}
