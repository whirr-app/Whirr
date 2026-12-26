import CoreSupport
import Foundation
import Observation
import Persistence
import PlayerCore
import SyncEngine

extension PlaybackModel {

  /// Swaps Now Playing with an Up Next row: the row starts as `start(queueItem:)` would, and once
  /// it has started, the title it displaced goes to the front of Up Next, so it resumes when the
  /// row finishes. A failed start returns nothing. With nothing playing, or the row's own title
  /// playing, this is a plain start.
  ///
  /// Like any Up Next start, it ends an active smart-list run (ADR 0016), so the displaced title
  /// is what plays next.
  public func swap(toQueueItem queueItem: ListeningQueueItem) async {
    await startQueueRow(queueItem, origin: .requested, displacing: nowPlayingIdentity)
  }

  /// Runs completion policy without retaining the model across SyncEngine or queue awaits. The
  /// bridge owns the durable task, so an async instance-method callback would otherwise form
  /// `model → bridge → task → model` while a non-cooperative close was suspended.
  internal static func driveCompletion(
    model: @escaping @MainActor () -> PlaybackModel?,
    sync: any PlaybackSyncing,
    queue: PlaybackQueueCoordinator,
    envelope: PlaybackEventBridge.Envelope,
    shouldAdvance: Bool
  ) async {
    let generation = envelope.modelGeneration
    guard
      let identity = ListeningIdentity.resolving(
        itemID: envelope.event.itemId, episodeID: envelope.event.episodeID)
    else { return }
    guard envelope.event.phase == .ended,
      model()?.beginCompletion(envelope) == true
    else { return }

    let sources = queue.sources
    await sync.notifyImmediateSyncTrigger(.closing)
    guard model()?.isCurrent(envelope) == true else { return }
    do {
      try await sync.stopSession()
    } catch {
      model()?.applyCompletionFailure(envelope: envelope, identity: identity)
      return
    }
    guard model()?.finishCompletedSession(envelope) == true else { return }

    // A completion that does not continue (a sleep timer, `endBehavior == .stop`) still closes
    // the finished session. Nothing plays, but a live smart-list or Up Next continuation is
    // prepared paused, so the finished title leaves the player with its next row ready.
    guard shouldAdvance else {
      await model()?.prepareContinuationPaused(
        after: identity, clearing: .wholeBookRow, generation: generation)
      return
    }

    let decision = await queue.decide(after: identity, clearing: .wholeBookRow, using: sources) {
      model()?.ownsGeneration(generation) == true
    }
    await model()?.apply(decision, after: identity, generation: generation, play: true)
  }

  /// A queued chapter reached its end: the player has paused there, mid-book. The book is not
  /// finished and its session stays open, so nothing closes; the next Up Next row starts, and with
  /// none the book stays loaded and paused at the chapter's end. When the listener chose "Start Up
  /// Next when this chapter ends", the row starts as a swap would: the book returns to the front
  /// of Up Next, unless the row is the book's own chapter.
  internal static func driveSegmentAdvance(
    model: @escaping @MainActor () -> PlaybackModel?,
    envelope: PlaybackEventBridge.Envelope
  ) async {
    guard envelope.event.segmentEnd == .reached, envelope.event.phase != .ended,
      model()?.isCurrent(envelope) == true
    else { return }
    // Not the event's own: it may have waited while the finished download took over the title.
    let generation = model()?.playbackGeneration
    let book = model()?.queue.takeChapterHandOff()
    let next = await model()?.queue.nextPlayableQueueRow()
    guard let generation, model()?.ownsGeneration(generation) == true, let next else { return }
    await model()?.startQueueRow(next, origin: .queueAdvance, displacing: book)
  }

  /// Starts an Up Next row that returns `displaced` to the front once it has started, unless the
  /// row is that title's own.
  private func startQueueRow(
    _ row: ListeningQueueItem, origin: PlaybackStartFailure.Origin, displacing displaced: ListeningIdentity?
  ) async {
    await start(
      itemID: row.identity.itemID, episodeID: row.identity.episodeID, fromStart: false,
      origin: origin, forceFreshSession: false, expectedGeneration: nil,
      extent: QueueStartExtent(row), displacing: displaced.flatMap { $0 == row.identity ? nil : $0 })
  }

  /// After the active title was finished without continuing playback: prepares the next
  /// smart-list or Up Next continuation paused, or does nothing, leaving presence to clear.
  ///
  /// `generation` is the caller's `playbackGeneration`, captured once its `stop()` has fully
  /// returned. A Play tapped during the finish write must win, so this acts only while it still
  /// owns that generation and nothing is active, and it passes the generation into `start`.
  ///
  /// A failure inside `start` is `start`'s own (recoverable, with the new row active and its
  /// banner visible). A failure before `start` leaves presence `nil`, where no surface exists, so
  /// it is logged and nothing is presented.
  internal func prepareContinuationPaused(
    after finished: ListeningIdentity, clearing: PlaybackQueueCoordinator.FinishedRowClearing, generation: Int
  ) async {
    guard ownsGeneration(generation), activeItemID == nil else { return }

    let decision = await queue.decide(after: finished, clearing: clearing, using: queue.sources) {
      ownsGeneration(generation) && activeItemID == nil
    }
    await apply(decision, after: finished, generation: generation, play: false)
  }

  private func apply(
    _ decision: PlaybackQueueCoordinator.Decision, after finished: ListeningIdentity,
    generation: Int, play: Bool
  ) async {
    guard ownsGeneration(generation), play || activeItemID == nil else { return }
    switch decision {
    case .finish:
      // A countdown carries into the next title, and there is none, unless the listener has just
      // chosen one. A paused preparation follows a timer that fired or a stop, which have ended it
      // already.
      if play, startsUnderWay == 0 { player.send(.endSleepTimer) }
    case .failure(let origin):
      if play {
        setQueueAdvanceFailure(identity: finished, origin: origin)
      } else {
        Self.log.error("Could not prepare paused continuation (\(String(describing: origin), privacy: .public))")
      }
    case .list(let candidate):
      await start(
        itemID: candidate.itemID, episodeID: candidate.episodeID, fromStart: false,
        origin: .listAdvance, forceFreshSession: false, expectedGeneration: generation, playAfterStart: play)
    case .row(let row):
      if play {
        await start(queueItem: row, origin: .queueAdvance)
        return
      }
      await start(
        itemID: row.identity.itemID, episodeID: row.identity.episodeID, fromStart: false,
        origin: .queueAdvance, forceFreshSession: false, expectedGeneration: generation,
        playAfterStart: false, extent: QueueStartExtent(row))
    }
  }

  /// What a start from an Up Next row plays: the whole title, or one chapter of a book. A chapter
  /// carries its row, the one thing that names it among the book's other chapter rows: a chapter
  /// start that consumed nothing would be peeked and replayed forever.
  internal enum QueueStartExtent: Sendable, Equatable {
    case whole
    case chapter(ListeningQueueRowChapter)

    init(_ row: ListeningQueueItem) {
      self = row.rowChapter.map(QueueStartExtent.chapter) ?? .whole
    }

    var chapter: ListeningQueueChapter? {
      if case .chapter(let queued) = self { queued.chapter } else { nil }
    }

    /// The row a start consumes beside the title's whole-book row.
    var rowID: Int64? {
      if case .chapter(let queued) = self { queued.rowID } else { nil }
    }
  }

  private func beginCompletion(_ envelope: PlaybackEventBridge.Envelope) -> Bool {
    let generation = envelope.modelGeneration
    guard isCurrent(envelope), completedGeneration != generation else { return false }
    completedGeneration = generation
    return true
  }

  private func applyCompletionFailure(
    envelope: PlaybackEventBridge.Envelope, identity: ListeningIdentity
  ) {
    guard isCurrent(envelope) else { return }
    setQueueAdvanceFailure(identity: identity, origin: .queueAdvance)
  }

  internal func setQueueAdvanceFailure(
    identity: ListeningIdentity, origin: PlaybackStartFailure.Origin,
    message: String = PlaybackCopy.genericStartFailure
  ) {
    setAutomaticStartFailure(
      itemID: identity.itemID, episodeID: identity.episodeID, origin: origin, message: message)
  }

  /// The failure state of an automatic start nobody is watching: the player shows the reason in
  /// `.recoverableError` and its Retry starts `failedStartIdentity` again, with the run and queue
  /// row the refused start carried.
  internal func setAutomaticStartFailure(
    itemID: String, episodeID: String?, origin: PlaybackStartFailure.Origin, message: String,
    run: RunIntent? = nil, extent: QueueStartExtent? = nil
  ) {
    setPhase(.recoverableError)
    failedStartIdentity = (itemID: itemID, episodeID: episodeID)
    failedStartRun = run
    failedStartExtent = extent
    setStartFailure(PlaybackStartFailure(message: message, origin: origin))
  }

  private func finishCompletedSession(_ envelope: PlaybackEventBridge.Envelope) -> Bool {
    guard isCurrent(envelope) else { return false }
    setActive(itemID: nil, episodeID: nil)
    setLoaded(itemID: nil, episodeID: nil, isStreaming: false)
    setPhase(.idle)
    return true
  }
}
