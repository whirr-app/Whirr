import ABSApi
import Foundation
import Persistence

extension PlaybackSessionCoordinator {
  public func stopSession() async throws {
    try await serialized {
      try await self.performStop(waitForServer: false)
    }
  }

  // MARK: - Lifecycle

  /// `.playing` and `.buffering` keep the session open with one immediate sync, and cadence
  /// continues under whatever bounded-background-task wrapping the caller applies (rule 7a). Every
  /// other phase (including `.idle`, where `performStop` is a safe no-op) takes the `stopSession`
  /// close path, atomically marking `closePending` then attempting close.
  ///
  /// `.buffering` keeps open because `PlaybackModel.mapCadencePhase` folds `.preparing`,
  /// `.buffering` and `.seeking` into it, so an ordinary scrub or stall reads as `.buffering`
  /// while audio runs; closing would leave live ticks nowhere to land and freeze the resume
  /// position at the second the screen locked. The opposite mistake (a session held open across a
  /// stall never resumed) costs nothing durable and is closed by the next stop, switch or
  /// fresh-process recovery; rule 7a prefers it.
  public func handleAppBackgrounded() async {
    guard Self.closesWhenBackgrounded(cadencePhase) else {
      await notifyImmediateSyncTrigger(.backgrounded)
      return
    }
    _ = try? await serialized {
      guard await self.shouldCloseWhenBackgrounded() else {
        await self.performDrainRequest(waitForCompletion: false)
        return
      }
      try await self.performStop(waitForServer: false)
    }
    // Keep the lifecycle background task alive through delivery without holding the device
    // chain if the listener returns and starts a download while the request is stalled.
    await waitForDrainCompletion()
  }

  private func shouldCloseWhenBackgrounded() -> Bool {
    Self.closesWhenBackgrounded(cadencePhase)
  }

  /// Only the local reconciliation holds the device chain, so a download can start while the
  /// server probes run. The next online start waits for their result.
  public func recoverOpenSessions() async {
    _ = try? await serialized {
      await self.beginRecovery()
    }
  }

  /// The logout preflight (see the protocol doc comment). The flag is set before entering the
  /// serialized chain, as a plain actor-isolated assignment, so it takes effect for every call
  /// that has not yet started its synchronous prefix, without waiting on what is queued ahead.
  public func quiesceForLogout() async {
    isQuiescedForLogout = true
    onlineRecovery?.cancel()
    displacedPlaybackItem = nil
    networkSubscriberTask?.cancel()
    networkSubscriberTask = nil
    _ = try? await serialized {
      try await self.performStop()
    }
  }

  /// The database is already owned by a different account. Disarm scheduling without
  /// issuing a close against whatever session is current in that database.
  public func retireForAccountChange() async {
    isQuiescedForLogout = true
    onlineRecovery?.cancel()
    networkSubscriberTask?.cancel()
    networkSubscriberTask = nil
    activePlaybackItem = nil
    displacedPlaybackItem = nil
    cachedOnlineTickTarget = nil
    await resetCadenceForSessionChange()
  }

  // MARK: - Session-gone recovery

  /// The recovery half of `OutboxDrainer`'s session-gone-404 classification, called once
  /// `PlaybackSessionStore.markSessionGone` has marked the dead session and preserved its last
  /// position. Touches no position/delta: it only decides whether a replacement session opens.
  /// Quiet: a failed replacement `/play` is swallowed like other best-effort attempts here.
  ///
  /// Gated on whether anyone is still listening, as `handleAppBackgrounded` is: `.playing` and
  /// `.buffering` (which `PlaybackModel.mapCadencePhase` also produces for a scrub) mean a
  /// listener is waiting; declining there leaves a live listen with no session, and rule 6 puts
  /// listening stats on the session flow alone (`persistTick`'s sessionless net keeps only the
  /// position).
  ///
  /// The phase says something is playing, not that this item is. The dead session is often an
  /// earlier stream whose `/sync` or `/close` reached the server late. Recovering it would start a
  /// session for an item nobody is listening to, and `performStart`'s account-scoped
  /// close-before-play would close the live session; `activePlaybackItem` would then name the
  /// wrong item, even the sessionless net would reject ticks, and the rest of the listen would be
  /// discarded. A session gone for anything this device is not playing has nothing to recover:
  /// `markSessionGone` already preserved its last position (rule 11).
  public func recoverFromSessionGone(itemID: String, episodeID: String?) async {
    guard Self.closesWhenBackgrounded(cadencePhase) == false else { return }
    // Positive mismatch only: `activePlaybackItem` names what this process started, so when it
    // names something else there is a live listen to protect. `nil` means nothing this process
    // started is playing, so nothing is displaced and the phase guard above is the whole test.
    if let active = activePlaybackItem, active.itemID != itemID || active.episodeID != episodeID {
      return
    }
    _ = try? await serialized {
      try await self.performStartKeepingPhase(itemID: itemID, episodeID: episodeID)
    }
  }

  // MARK: - Stop

  private func performStop(waitForServer: Bool = true) async throws {
    if waitForServer { await onlineRecovery?.value }
    // The close path freezes `globalPosition` as read from the database, so flush the
    // accumulated tick first to freeze the last ticked position.
    flushPendingProgressTick()
    progressThrottle.reset()
    cachedOnlineTickTarget = nil
    if let active = activePlaybackItem {
      retiredPlaybackItem = RetiredPlaybackItem(item: active, stoppedAt: clock.now())
    }
    unarmedPlaybackCandidate = nil
    activePlaybackItem = nil
    displacedPlaybackItem = nil
    guard let accountId = try await accountDAO.fetchAsync()?.id else { return }
    try await closeActiveLocalSessionIfPresent(accountId: accountId)
    try await closeActiveSessionIfPresent(accountId: accountId, waitForServer: waitForServer)
  }

  // MARK: - Fresh-process recovery

  private func beginRecovery() async {
    await onlineRecovery?.value
    guard !isQuiescedForLogout, let record = try? await accountDAO.fetchAsync(),
      let accountId = record.id, let account = try? tokenAccount(for: record)
    else { return }

    await closeLeftoverLocalSession(accountId: accountId)

    let existing = try? await sessionStore.fetchActiveSessionAsync(accountId: accountId)
    // A logout during either fetch found no probe task to cancel, so none may start after it.
    guard !isQuiescedForLogout else { return }
    // A crash before the server id was persisted leaves no address for a close. Free that
    // slot locally before any start. The orphan sweep can still find the server copy.
    if let id = existing?.id, existing?.serverSessionId == nil {
      _ = try? sessionStore.markSessionGone(sessionId: id, now: clock.now())
    }
    recoveringSessionID = existing?.id
    onlineRecovery = Task {
      await self.probeServerSessions(
        account: account, deviceID: record.clientUUID, trackedID: existing?.serverSessionId)
    }
  }

  /// The app being killed leaves its local session open, and an open one keeps its place over any pulled
  /// row but a reset. One the server has all of protects nothing, so it is closed here. One with unsent listening stays
  /// open for the next start to resume.
  private func closeLeftoverLocalSession(accountId: Int64) async {
    guard activePlaybackItem == nil,
      let leftover = try? await sessionStore.fetchActiveOfflineSessionAsync(accountId: accountId),
      PlaybackSessionStore.hasUnacknowledgedActivity(leftover) == false
    else { return }
    _ = try? await closeActiveLocalSessionIfPresent(accountId: accountId)
  }

  private func probeServerSessions(account: TokenAccount, deviceID: String, trackedID: String?) async {
    defer { recoveringSessionID = nil }
    if let trackedID {
      do {
        let session = try await client.fetchPlaybackSession(account: account, sessionID: trackedID)
        // Once a switch has claimed this row, its ordered outbox owns any gone response.
        if session == nil, !Task.isCancelled, let id = recoveringSessionID {
          _ = try? sessionStore.markSessionGone(sessionId: id, now: clock.now())
        }
      } catch {
        // An ambiguous response never proves the session is gone.
      }
    }
    // Best effort: closes a post-`/play` orphan this installation left with no local record, and
    // never another device's session. A 404 here reads as an empty list (API-CONVENTIONS rule 6a).
    // Exclude the original tracked session even if its queued close completed during the GET.
    guard !Task.isCancelled,
      let sessions = try? await client.fetchOpenPlaybackSessions(account: account)
    else { return }
    for session in sessions where session.deviceID == deviceID && session.id != trackedID {
      guard !Task.isCancelled else { return }
      _ = try? await client.closePlaybackSession(account: account, sessionID: session.id)
    }
  }

  // MARK: - Close

  /// Freezes and durably persists `closePending` for the account's locally active session (if
  /// any), before requesting the ordered outbox drain (API-CONVENTIONS rule 9). Used by
  /// `stopSession` and a switch's freeze-former-session step. Only the drainer may send or
  /// acknowledge the close: it first sends every earlier sync row and includes the frozen final
  /// position in the body. Failure leaves the durable queue for retry.
  func closeActiveSessionIfPresent(accountId: Int64, waitForServer: Bool) async throws {
    recoveringSessionID = nil
    // Whether or not anything gets closed, the locally active session's identity is changing
    // (stop, or a switch's freeze-former-session step). Cancel its cadence deadline before any
    // further `await` so it can never fire against whatever session replaces it.
    await resetCadenceForSessionChange()

    guard let existing = try await sessionStore.fetchActiveSessionAsync(accountId: accountId),
      let existingId = existing.id
    else { return }
    preparedBySessionID[existingId] = nil

    if existing.closePending {
      // A previous attempt already froze and queued this close. Requesting another drain is safe:
      // the outbox owns retry timing, per-entity ordering, and in-flight coalescing.
    } else {
      let closeTick = PlaybackSessionClose(
        globalPosition: existing.globalPosition, deltaSecondsSinceLastSend: 0,
        localSequence: existing.lastLocalSequence, now: clock.now())
      _ = try await sessionStore.closeAsync(sessionId: existingId, tick: closeTick)
    }

    if waitForServer {
      await performFinalizationDrainRequest()
    } else {
      // Local playback has its own unique slot. Only the durable freeze must precede it.
      await performDrainRequest(waitForCompletion: false)
    }
  }

  /// Local-session analogue of `closeActiveSessionIfPresent`. Freezes the active offline session
  /// (if any) to `.closedAwaitingUpload` and enqueues its one `localSessionUpload` outbox row,
  /// entirely locally (rule 10), or deletes it if the server lacks nothing. Returns
  /// whether a session was closed; `performStart` fires the "offline-session close while
  /// non-offline" upload-drain trigger only then.
  @discardableResult
  func closeActiveLocalSessionIfPresent(accountId: Int64) async throws -> Bool {
    await resetCadenceForSessionChange()

    guard let existing = try await sessionStore.fetchActiveOfflineSessionAsync(accountId: accountId),
      let existingId = existing.id
    else { return false }
    preparedBySessionID[existingId] = nil

    let closeTick = PlaybackSessionClose(
      globalPosition: existing.globalPosition, deltaSecondsSinceLastSend: 0,
      localSequence: existing.lastLocalSequence, now: clock.now())
    _ = try await sessionStore.closeLocalSessionAsync(sessionId: existingId, tick: closeTick)
    return true
  }
}
