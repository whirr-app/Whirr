import CoreSupport
import Foundation
import Observation
import Persistence
import PlayerCore
import SyncEngine

extension PlaybackModel {

  /// Every play-shaped entry point (the toggles below, and the lock-screen/Control Center commands
  /// that otherwise send bare `PlayerIntent`s past this model) must consult this first. A play
  /// after a timer-owned close has to open a fresh local session, never resume audio no session
  /// records; a play on a stream that stalled, or was paused before it recovered from buffering,
  /// has to prepare a new session, since a bare intent would only restart the dead item. `true`
  /// means the command was taken and the fresh start is underway.
  ///
  /// `supersedingWaitingStarts` is false for a resume the listener did not ask for, such as the
  /// system's after an interruption: a start the listener is still waiting on must win over it.
  /// Only an explicit resume retries a still-intended buffer here. Toggles and system resumes
  /// keep their existing handling of that state.
  @discardableResult
  public func resumeThroughFreshSessionIfNeeded(
    supersedingWaitingStarts: Bool = true, explicitResume: Bool = false
  ) -> Bool {
    resumeThroughFreshLocalSessionIfLatched(supersedingWaitingStarts: supersedingWaitingStarts)
      || resumeThroughFreshStreamSessionIfDead(
        supersedingWaitingStarts: supersedingWaitingStarts, explicitResume: explicitResume)
  }

  private func resumeThroughFreshLocalSessionIfLatched(supersedingWaitingStarts: Bool) -> Bool {
    guard let pending = freshLocalSessionOnNextPlay,
      isLoaded(itemID: pending.itemID, episodeID: pending.episodeID)
    else { return false }
    Task { [weak self] in
      await self?.start(
        itemID: pending.itemID, episodeID: pending.episodeID, fromStart: false, origin: .requested,
        forceFreshSession: false, expectedGeneration: nil, supersedingWaitingStarts: supersedingWaitingStarts)
    }
    return true
  }

  /// A stalled stream is refused a bare intent by `PlayerReducer`, so without this the player's
  /// own play button would do nothing there. A buffering stream nobody wants played has been
  /// paused mid-wait and may never report ready. The latch stays set until the fresh session
  /// loads (`setLoaded`), so a second play while it prepares is taken too and shares the one
  /// in-flight preparation, rather than sending a bare intent to the dead item.
  private func resumeThroughFreshStreamSessionIfDead(
    supersedingWaitingStarts: Bool, explicitResume: Bool
  ) -> Bool {
    guard let itemID = loadedItemID,
      needsStreamRecovery(itemID: itemID, episodeID: loadedEpisodeID, explicitResume: explicitResume)
    else { return false }
    _ = issueFreshRecovery(
      itemID: itemID, episodeID: loadedEpisodeID, origin: .requested,
      supersedingWaitingStarts: supersedingWaitingStarts)
    return true
  }

  internal func needsStreamRecovery(
    itemID: String, episodeID: String?, explicitResume: Bool
  ) -> Bool {
    guard isStreamingSource, isLoaded(itemID: itemID, episodeID: episodeID) else { return false }
    if !player.isPlaybackIntended {
      return Self.isDeadSessionPhase(phase)
        || (freshStreamSessionOnNextPlay?.itemID == itemID
          && freshStreamSessionOnNextPlay?.episodeID == episodeID)
    }
    return explicitResume
      && PlaybackAvailability.remotePlaybackUnavailable(
        phase: phase, isStreamingSource: isStreamingSource, reachability: serverReachability(),
        itemID: itemID)
  }

  /// Whether the next play of this loaded title goes through `start` rather than resuming in place.
  public func nextPlayStartsFresh(itemID: String, episodeID: String?) -> Bool {
    freshLocalSessionOnNextPlay?.itemID == itemID && freshLocalSessionOnNextPlay?.episodeID == episodeID
  }

  public func togglePlayPause() {
    if resumeThroughFreshSessionIfNeeded() { return }
    player.send(.toggle)
  }

  /// Toggles only when the requested item is the item PlayerCore has actually loaded.
  public func togglePlayPause(itemID: String) {
    guard activeItemID == itemID, loadedItemID == itemID, activeEpisodeID == loadedEpisodeID else {
      return
    }
    if resumeThroughFreshSessionIfNeeded() { return }
    player.send(.toggle)
  }

  /// Episode-scoped toggle, the counterpart to `isPlaybackIntended(for:episodeID:)`: a per-episode
  /// affordance must not pause a sibling episode of the same show.
  public func togglePlayPause(itemID: String, episodeID: String?) {
    guard isLoaded(itemID: itemID, episodeID: episodeID) else { return }
    if resumeThroughFreshSessionIfNeeded() { return }
    player.send(.toggle)
  }

  /// One tap for a transport surface: an active, loaded item toggles, so it pauses and never
  /// restarts; a retained-but-inactive item starts from its saved position. The branch every
  /// player surface shares, in one place.
  public func togglePlayPauseOrPlay(itemID: String, episodeID: String?) async {
    if activeItemID == itemID, loadedItemID == itemID {
      togglePlayPause(itemID: itemID)
    } else {
      await play(itemID: itemID, episodeID: episodeID)
    }
  }

  public func seek(toGlobalOffset offset: Double) {
    if keepMoveWhileReopening(.seek(toGlobalOffset: offset)) { return }
    player.send(.seek(toGlobalOffset: offset))
  }

  /// Seeks only when the target is the item PlayerCore has actually loaded.
  public func seek(itemID: String, toGlobalOffset offset: Double) {
    guard activeItemID == itemID, loadedItemID == itemID, activeEpisodeID == loadedEpisodeID else {
      return
    }
    if keepMoveWhileReopening(.seek(toGlobalOffset: offset)) { return }
    player.send(.seek(toGlobalOffset: offset))
  }

  /// Relative movement against the loaded item, and the only transport that may run past the end
  /// and finish the item (`PlayerIntent.skip`). Guarded on identity like `seek` above.
  public func skipLoaded(itemID: String, episodeID: String?, by delta: Double) {
    guard activeItemID == itemID, loadedItemID == itemID, activeEpisodeID == loadedEpisodeID,
      loadedEpisodeID == episodeID
    else { return }
    if keepMoveWhileReopening(.skip(by: delta)) { return }
    player.send(.skip(by: delta))
  }

  /// Moves to the adjacent chapter for the requested item. A loaded session delegates to
  /// PlayerCore, whose chapter-boundary and previous-chapter restart rules stay the source of
  /// truth. A retained item is prepared at the resolved chapter start and left paused; it must
  /// never briefly start audio.
  ///
  /// A cold start is allowed only for the bookmark the shell displays, and taps while that item is
  /// preparing are ignored. The start operation tail still protects cleanup if another item
  /// supersedes it.
  public func navigateChapter(
    itemID: String, episodeID: String? = nil, forward: Bool,
    fallbackChapterMap: PlaybackChapterMap
  ) async {
    if isLoaded(itemID: itemID, episodeID: episodeID) {
      let move: PlayerIntent = forward ? .nextChapter : .previousChapter
      if !keepMoveWhileReopening(move) { player.send(move) }
      return
    }

    // `activeItemID` moves before preparation completes. Do not let a repeated tap enqueue a
    // duplicate cold preparation or accidentally target the previous loaded item.
    if activeItemID == itemID, activeEpisodeID == episodeID,
      loadedItemID != itemID || loadedEpisodeID != episodeID
    {
      return
    }
    guard activeItemID == nil else { return }

    guard let bookmark = displayedItem,
      bookmark.serverItemId == itemID,
      bookmark.episodeID == episodeID
    else { return }

    let savedPosition = displayedItemPositionSeconds
    guard savedPosition.isFinite, savedPosition >= 0,
      let target = Self.chapterNavigationTarget(
        in: fallbackChapterMap, position: savedPosition, forward: forward)
    else { return }

    let requestedGeneration = playbackGeneration
    await start(
      itemID: itemID, episodeID: episodeID, fromStart: false, origin: .requested,
      forceFreshSession: false, expectedGeneration: requestedGeneration, playAfterStart: false,
      initialPosition: target.start)
  }

  internal static func chapterNavigationTarget(
    in map: PlaybackChapterMap, position: Double, forward: Bool
  ) -> PlaybackChapter? {
    if forward { return map.nextChapter(after: position) }

    guard let current = map.currentChapter(at: position) else {
      return map.previousChapter(before: position)
    }
    if position - current.start > 3 {
      return current
    }
    return map.previousChapter(before: position) ?? current
  }

  /// The item-detail chapter list's and history list's "jump to a specific position" affordance.
  /// An episode carries its timestamp with the load to override the automatic intro. A book
  /// seeks directly when `itemID` is already the active session, otherwise starts a fresh session
  /// first and then seeks. A failed `start` leaves nothing to seek (`activeItemID` stays `nil`),
  /// so no seek intent is sent in that case.
  public func startOrSeek(itemID: String, toGlobalOffset offset: Double, episodeID: String? = nil) async {
    if activeItemID == itemID, activeEpisodeID == episodeID {
      if loadedItemID != itemID || loadedEpisodeID != episodeID {
        pendingStartSeek = (
          itemID: itemID, episodeID: episodeID, generation: playbackGeneration, offset: offset
        )
        return
      }
      seek(itemID: itemID, toGlobalOffset: offset)
      return
    }
    if let episodeID {
      guard offset.isFinite else { return }
      await start(
        itemID: itemID, episodeID: episodeID, fromStart: false, origin: .requested,
        forceFreshSession: false, expectedGeneration: playbackGeneration, initialPosition: max(0, offset))
    } else {
      await start(itemID: itemID)
      seek(itemID: itemID, toGlobalOffset: offset)
    }
  }

  /// Retries the failure represented by the current model state. Preparation failures start the
  /// failed identity again; a dead streamed session goes through the same generation-owned start
  /// transaction as every other play request; an engine failure remains PlayerCore's concern.
  @discardableResult
  public func retry() -> Bool {
    if let failure = startFailure, let failedStartIdentity {
      return issueFreshRecovery(
        itemID: failedStartIdentity.itemID, episodeID: failedStartIdentity.episodeID,
        origin: failure.origin, run: failedStartRun, extent: failedStartExtent)
    }

    if isStreamingSource,
      let itemID = activeItemID,
      Self.isDeadSessionPhase(phase)
    {
      return issueFreshRecovery(itemID: itemID, episodeID: activeEpisodeID, origin: .requested)
    }

    player.send(.retry)
    return true
  }

  private func issueFreshRecovery(
    itemID: String, episodeID: String?, origin: PlaybackStartFailure.Origin,
    run: RunIntent? = nil, extent: QueueStartExtent? = nil, supersedingWaitingStarts: Bool = true
  ) -> Bool {
    guard stalledRecoveryTask == nil else { return false }
    let issuedGeneration = playbackGeneration
    let task = Task { [weak self] in
      guard let self else { return }
      guard Task.isCancelled == false, self.playbackGeneration == issuedGeneration else {
        self.stalledRecoveryTask = nil
        return
      }
      // Stop/logout must not cancel the start operation itself once this task has handed it off;
      // the start operation owns the generation check around every durable await.
      self.stalledRecoveryTask = nil
      await self.start(
        itemID: itemID, episodeID: episodeID, fromStart: false, origin: origin,
        forceFreshSession: true, expectedGeneration: issuedGeneration, run: run, extent: extent,
        supersedingWaitingStarts: supersedingWaitingStarts)
    }
    stalledRecoveryTask = task
    return true
  }

  // MARK: - Retained-item intents: play/skip a not-yet-active retained item

  /// Resumes the retained item named by `itemID` from its saved position. An already-active
  /// retained item is resumed synchronously, with no `await` before the `.play` intent reaches
  /// the player. An inactive one goes through `start`'s prepare-then-act path, which chooses the
  /// place to start from.
  public func play(itemID: String) async {
    guard let item = displayedItem, item.serverItemId == itemID else { return }
    await play(itemID: itemID, episodeID: item.episodeID)
  }

  public func play(itemID: String, episodeID: String?) async {
    if activeItemID == itemID, activeEpisodeID == episodeID,
      loadedItemID == itemID, loadedEpisodeID == episodeID,
      Self.isResumable(phase)
    {
      if nextPlayStartsFresh(itemID: itemID, episodeID: episodeID)
        || needsStreamRecovery(itemID: itemID, episodeID: episodeID, explicitResume: true)
      {
        await start(itemID: itemID, episodeID: episodeID)
        return
      }
      player.send(.play)
      return
    }
    // The shell already displays `activeItemID` while `start` is suspended. Do not let a tap
    // during that window operate on the previous loaded item or initiate a duplicate start.
    if activeItemID == itemID, loadedItemID != itemID { return }
    guard let item = displayedItem, item.serverItemId == itemID,
      item.episodeID == episodeID
    else { return }
    let savedPosition = displayedItemPositionSeconds
    await start(itemID: itemID, episodeID: episodeID)
    guard let place = savedPlacePastTheEnd(savedPosition, declaredEnd: item.durationSeconds) else { return }
    seek(itemID: itemID, toGlobalOffset: place)
  }

  /// The saved place when it lies past the declared end and the start was clamped to that end. A
  /// seek reaches it once the player has seen the audio's real length, which can happen before the
  /// start returns; `declaredEnd` is the length before that, and a feed can give it as 0. Otherwise
  /// nil, and the start's own place stands: it has already weighed this device's saved place against
  /// a newer one from the server or from a Watch that was playing, so seeking back to the saved
  /// place would undo it.
  private func savedPlacePastTheEnd(_ saved: Double, declaredEnd: Double?) -> Double? {
    guard let length = player.state.item?.timeline.totalDuration else { return nil }
    let end = declaredEnd.map { $0 > 0 ? min(length, $0) : length } ?? length
    guard saved > end, abs(player.state.globalPosition - end) < 1 else { return nil }
    return saved
  }

  /// Skips the displayed item named by `itemID` by `delta` seconds, clamped at zero. The
  /// already-active item is skipped synchronously against `currentTime`, with no `await` before the
  /// `.seek` intent (like `play(itemID:)`'s fast path), bypassing the coalescer. A not-yet-active
  /// item must first `start`; see `retainedSkipPreparationTask` for coalescing taps meanwhile.
  ///
  /// The in-flight-preparation check runs before the already-active check: `start` sets
  /// `activeItemID` well before `startSession` resolves, so a tap during our own coalesced
  /// preparation would look active and seek at once instead of folding into the accumulated offset.
  public func skip(itemID: String, by delta: Double) async {
    guard let item = displayedItem, item.serverItemId == itemID else { return }
    await skip(itemID: itemID, episodeID: item.episodeID, by: delta)
  }

  /// Bounded relative movement for surfaces that are a scrub rather than a skip, such as the
  /// scrubber's VoiceOver adjustable action. It can never finish the item: an assistive nudge along
  /// a slider must not consume an Up Next row. The Skip Forward control remains available and does.
  public func adjust(itemID: String, episodeID: String?, by delta: Double) async {
    if activeItemID == itemID, activeEpisodeID == episodeID,
      loadedItemID == itemID, loadedEpisodeID == episodeID
    {
      if keepMoveWhileReopening(.skip(by: delta), canFinish: false) { return }
      seek(itemID: itemID, toGlobalOffset: max(0, currentTime + delta))
      return
    }
    await skip(itemID: itemID, episodeID: episodeID, by: delta)
  }

  public func skip(itemID: String, episodeID: String?, by delta: Double) async {
    let targetEpisodeID = episodeID
    if let inFlight = retainedSkipPreparationTask,
      retainedSkipPreparationItemID == itemID,
      retainedSkipPreparationEpisodeID == targetEpisodeID
    {
      pendingRetainedSkipOffset += delta
      await inFlight.value
      return
    }

    if activeItemID == itemID, activeEpisodeID == targetEpisodeID,
      loadedItemID == itemID, loadedEpisodeID == targetEpisodeID
    {
      // Relative, not an absolute seek to `currentTime + delta`: only the skip intent is allowed to
      // run past the end and finish the item, and PlayerCore resolves the target from the position
      // it actually holds rather than this model's mirrored copy of it.
      skipLoaded(itemID: itemID, episodeID: targetEpisodeID, by: delta)
      return
    }

    // `activeItemID` changes before preparation finishes, while `loadedItemID` still identifies
    // the previous player item. Controls are disabled in this state; this guard also makes the
    // model boundary safe if an already-enqueued tap arrives anyway.
    if activeItemID == itemID, loadedItemID != itemID { return }
    guard let item = displayedItem, item.serverItemId == itemID,
      item.episodeID == targetEpisodeID
    else { return }

    let savedPosition = displayedItemPositionSeconds
    pendingRetainedSkipOffset = delta
    retainedSkipPreparationItemID = itemID
    retainedSkipPreparationEpisodeID = targetEpisodeID
    let task = Task { [weak self] () -> Void in
      guard let self else { return }
      await self.performRetainedSkipPreparation(
        itemID: itemID, episodeID: item.episodeID, savedPosition: savedPosition,
        declaredEnd: item.durationSeconds)
    }
    retainedSkipPreparationTask = task
    await task.value
  }

  /// Sole owner of the in-flight `start` for a retained-item skip, and applies the accumulated
  /// offset once. `start`'s failure contract already records the failure report
  /// (`startFailureMessage`) and leaves `activeItemID`/`displayedItem` untouched, so on failure
  /// this only skips the seek.
  private func performRetainedSkipPreparation(
    itemID: String, episodeID: String?, savedPosition: Double, declaredEnd: Double?
  ) async {
    await start(itemID: itemID, episodeID: episodeID)
    defer {
      retainedSkipPreparationTask = nil
      retainedSkipPreparationItemID = nil
      retainedSkipPreparationEpisodeID = nil
      pendingRetainedSkipOffset = 0
    }
    guard loadedItemID == itemID else { return }
    let place = savedPlacePastTheEnd(savedPosition, declaredEnd: declaredEnd) ?? player.state.globalPosition
    seek(itemID: itemID, toGlobalOffset: max(0, place + pendingRetainedSkipOffset))
  }
}
