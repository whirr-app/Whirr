import Foundation
import Persistence
import PlayerCore
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

extension PlaybackModelTests {
  // MARK: - Retained displayed item: independent of the active session

  @Test func successfulStartWritesTheBookmarkOnlyAfterPreparationSucceeds() async {
    let (model, _, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    sync.holdStartSession()

    let task = Task { await model.start(itemID: "item-1") }
    await sync.waitForCalls { $0.contains(.startSession(itemID: "item-1", episodeID: nil)) }
    #expect(bookmarkStore.setBookmarkCalls.isEmpty, "must not write before startSession resolves")

    sync.releaseStartSession(with: .success(Self.preparedPlayback(startPosition: 0)))
    await task.value

    #expect(bookmarkStore.setBookmarkCalls == ["item-1"])
  }

  @Test func failedStartLeavesThePreviousBookmarkIntact() async {
    let (model, _, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    sync.stubStartSession(.success(Self.preparedPlayback(startPosition: 0)))
    await model.start(itemID: "item-1")
    #expect(bookmarkStore.setBookmarkCalls == ["item-1"])

    // The branch where `sync.startSession` itself throws.
    sync.stubStartSession(.failure(PlaybackCoordinatorError.unknownItem("item-2")))
    await model.start(itemID: "item-2")
    #expect(
      bookmarkStore.setBookmarkCalls == ["item-1"],
      "a failed start must never write over the retained bookmark")

    // The cancelled/invalid-manifest branch after `startSession` returns: the session opens
    // durably but the driving task is cancelled before the player is ever handed the item: closed
    // rather than orphaned, and no bookmark write for a session that was never actually loaded.
    sync.holdStartSession()
    let task = Task { await model.start(itemID: "item-3") }
    await sync.waitForCalls { $0.contains(.startSession(itemID: "item-3", episodeID: nil)) }
    task.cancel()
    sync.releaseStartSession(with: .success(Self.preparedPlayback(itemID: "item-3", startPosition: 0)))
    await task.value

    #expect(
      bookmarkStore.setBookmarkCalls == ["item-1"],
      "a cancelled start must never write a bookmark either")
  }

  @Test func stopClearsTheActiveSessionButKeepsTheRetainedItem() async {
    let (model, _, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    sync.stubStartSession(.success(Self.preparedPlayback(startPosition: 0)))
    await model.start(itemID: "item-1")
    let bookmark = Self.bookmark(itemID: "item-1")
    bookmarkStore.push(bookmark)
    await Self.waitForDisplayState(model) { $0.displayedItem == bookmark }

    await model.stop()

    #expect(model.activeItemID == nil)
    #expect(model.phase == .idle)
    #expect(model.displayedItem == bookmark, "stop must not clear the retained item projection")
  }

  @Test func endedItemStaysRetainedWithFinishedStatus() async {
    let (model, player, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    sync.stubStartSession(.success(Self.preparedPlayback(startPosition: 0)))
    await model.start(itemID: "item-1")
    let bookmark = Self.bookmark(itemID: "item-1", isFinished: true)
    bookmarkStore.push(bookmark)
    await Self.waitForDisplayState(model) { $0.displayedItem == bookmark }

    player.pushProgress(
      PlaybackProgressEvent(sequence: 1, itemId: "item-1", phase: .ended, currentTime: 100, listenedDelta: 1))
    await Self.waitForDisplayState(model) { $0.phase == .ended }
    // `.ended` is the ingest phase; completion clears the session asynchronously after it.
    await Self.waitForDisplayState(model) { $0.activeItemID == nil }

    #expect(model.displayedItem == bookmark)
    #expect(model.displayedItem?.isFinished == true)
    #expect(
      model.nowPlayingIdentity == nil,
      "a finished retained item supplies metadata only; it is never presented as now playing")
  }

  @Test func aFinishEmissionClearsPresenceAndAResetRestoresIt() async throws {
    let (model, _, _, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    let expected = try #require(ListeningIdentity.audiobook(itemID: "item-1"))
    let unfinished = Self.bookmark(itemID: "item-1")
    bookmarkStore.push(unfinished)
    await Self.waitForDisplayState(model) { $0.displayedItem == unfinished }
    #expect(model.activeItemID == nil)
    #expect(model.nowPlayingIdentity == expected)

    bookmarkStore.push(Self.bookmark(itemID: "item-1", isFinished: true, positionSeconds: 100))
    await Self.waitForDisplayState(model) { $0.nowPlayingIdentity == nil }
    #expect(model.activeItemID == nil)
    #expect(model.displayedItem?.isFinished == true)

    bookmarkStore.push(Self.bookmark(itemID: "item-1"))
    await Self.waitForDisplayState(model) {
      $0.displayedItem?.isFinished == false && $0.nowPlayingIdentity == expected
    }
    #expect(model.displayedItem?.isFinished == false)
  }

  @Test func anActiveTitleIsPresentedRegardlessOfItsFinishedFlag() async throws {
    let (model, _, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    let expected = try #require(ListeningIdentity.audiobook(itemID: "item-1"))
    let bookmark = Self.bookmark(itemID: "item-1", isFinished: true)
    bookmarkStore.push(bookmark)
    await Self.waitForDisplayState(model) { $0.displayedItem == bookmark }
    sync.stubStartSession(.success(Self.preparedPlayback(startPosition: 0)))

    await model.start(itemID: "item-1")

    #expect(model.nowPlayingIdentity == expected)
  }

  /// Mark as Finished stops first and writes the finished progress after: the stop falls back to
  /// the same, still-unfinished bookmark, so the mini player must not blink through an empty
  /// identity between the two.
  @Test func markAsFinishedNeverPublishesAnIntermediateIdentity() async throws {
    let (model, _, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    let expected = try #require(ListeningIdentity.audiobook(itemID: "item-1"))
    let unfinished = Self.bookmark(itemID: "item-1")
    bookmarkStore.push(unfinished)
    await Self.waitForDisplayState(model) { $0.displayedItem == unfinished }
    sync.stubStartSession(.success(Self.preparedPlayback(startPosition: 0)))
    await model.start(itemID: "item-1")
    #expect(model.nowPlayingIdentity == expected)

    let changes = ChangeCounter()
    withObservationTracking {
      _ = model.nowPlayingIdentity
    } onChange: {
      changes.mark()
    }

    await model.stop()
    #expect(
      model.nowPlayingIdentity == expected,
      "stopping falls back to the same, still-unfinished bookmark")
    #expect(changes.count == 0, "stopping must not publish an intermediate empty identity")

    bookmarkStore.push(Self.bookmark(itemID: "item-1", isFinished: true))
    await Self.waitForDisplayState(model) { $0.nowPlayingIdentity == nil }
    #expect(changes.count == 1)
  }

  @Test func coldRestoreProjectsTheRetainedItemWithoutStartingPlayback() async {
    let (model, player, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    let bookmark = Self.bookmark(itemID: "item-1")
    bookmarkStore.push(bookmark)

    await Self.waitForDisplayState(model) { $0.displayedItem == bookmark }

    #expect(model.activeItemID == nil)
    #expect(model.phase == .idle)
    #expect(player.intents.isEmpty)
    #expect(
      Self.startSessionCount(sync.calls) == 0,
      "observing the retained item must never itself start a session")
  }

  @Test func logoutClearsRetainedItemAndBookmark() async throws {
    let (model, _, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    sync.stubStartSession(.success(Self.preparedPlayback(startPosition: 0)))
    await model.start(itemID: "item-1")
    let bookmark = Self.bookmark(itemID: "item-1")
    bookmarkStore.push(bookmark)
    await Self.waitForDisplayState(model) { $0.displayedItem == bookmark }

    try await model.logout()

    #expect(model.displayedItem == nil)

    // A late emission after logout must never resurrect the retained item. Pushing and then
    // finishing the stream lets a still-live observation task drain the emission and exit, so
    // awaiting it gives the emission every chance to land; a cancelled task has already stopped.
    let observation = try #require(model.presentation.bookmarkTask)
    bookmarkStore.push(bookmark)
    bookmarkStore.finishObservations()
    await observation.value
    #expect(model.displayedItem == nil)
  }

  @Test func missingOrSoftDeletedRetainedItemIsNotDisplayed() async {
    let (model, _, _, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    let bookmark = Self.bookmark(itemID: "item-1")
    bookmarkStore.push(bookmark)
    await Self.waitForDisplayState(model) { $0.displayedItem == bookmark }

    bookmarkStore.push(nil)
    await Self.waitForDisplayState(model) { $0.displayedItem == nil }

    #expect(model.displayedItem == nil)
  }

  // MARK: - Retained-item intents: play/skip a not-yet-active retained item

  /// The branch every transport surface shares: an active, loaded item toggles (pauses); it never
  /// restarts a session just because Play was tapped.
  @Test func togglePlayPauseOrPlayTogglesTheActiveLoadedItem() async {
    let (model, player, _, _, _) = await Self.makeStartedModel()
    let intentsBefore = player.intents

    await model.togglePlayPauseOrPlay(itemID: "item-1", episodeID: nil)

    #expect(Array(player.intents.dropFirst(intentsBefore.count)) == [.toggle])
  }

  @Test func togglePlayPauseOrPlayStartsARetainedInactiveItem() async {
    let (model, player, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    let bookmark = Self.bookmark(itemID: "item-1")
    bookmarkStore.push(bookmark)
    await Self.waitForDisplayState(model) { $0.displayedItem == bookmark }
    sync.stubStartSession(.success(Self.preparedPlayback(itemID: "item-1", startPosition: 0)))

    await model.togglePlayPauseOrPlay(itemID: bookmark.serverItemId, episodeID: bookmark.episodeID)

    #expect(sync.calls.contains(.startSession(itemID: "item-1", episodeID: nil)))
    #expect(player.intents.contains(.toggle) == false)
  }

  /// A Watch that was playing hands over its place, and the server may hold a newer one. Either
  /// reaches the load, and seeking back to this device's saved place afterwards would undo it.
  @Test(arguments: [nil, 60.0])
  func retainedPlayKeepsThePlaceTheStartChose(handedOver: Double?) async throws {
    let (model, player, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    let bookmark = Self.bookmark(itemID: "item-1")
    bookmarkStore.push(bookmark)
    await Self.waitForDisplayState(model) { $0.displayedItem == bookmark }
    let prepared = Self.preparedPlayback(startPosition: 40)
    sync.stubStartSession(.success(prepared))
    model.authorizePlaybackStart = { _, _ in .allowed(position: handedOver) }
    try Self.adoptLoad(of: prepared, at: handedOver ?? 40, by: player)

    await model.play(itemID: bookmark.serverItemId)

    #expect(sync.calls.contains(.startSession(itemID: "item-1", episodeID: nil)))
    #expect(model.activeItemID == "item-1")
    let loads = player.intents.compactMap { intent -> Double? in
      if case .load(_, let position, _, _) = intent { return position } else { return nil }
    }
    #expect(loads == [handedOver ?? 40])
    #expect(player.intents.last == .play, "no seek follows the start")
  }

  /// A feed can list an episode as shorter than it is, or as lasting no time at all. Being past that
  /// end does not mean that the start was held back to it.
  @Test(arguments: [0, 30.0])
  func aPlaceHandedOverPastTheListedEndStands(listedEnd: Double) async throws {
    let (model, player, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    let bookmark = Self.bookmark(itemID: "item-1", positionSeconds: 45, durationSeconds: listedEnd)
    bookmarkStore.push(bookmark)
    await Self.waitForDisplayState(model) { $0.displayedItem == bookmark }
    let prepared = Self.preparedPlayback(startPosition: 45)
    sync.stubStartSession(.success(prepared))
    model.authorizePlaybackStart = { _, _ in .allowed(position: 60) }
    try Self.adoptLoad(of: prepared, at: 60, by: player)

    await model.play(itemID: bookmark.serverItemId)

    #expect(player.intents.last == .play, "no seek follows the start")
  }

  @Test func retainedForwardPreparesThenSeeksThirtySecondsPastWhereTheStartLanded() async throws {
    let (model, player, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    let bookmark = Self.bookmark(itemID: "item-1")
    bookmarkStore.push(bookmark)
    await Self.waitForDisplayState(model) { $0.displayedItem == bookmark }
    let prepared = Self.preparedPlayback(startPosition: 40)
    sync.stubStartSession(.success(prepared))
    try Self.adoptLoad(of: prepared, at: 40, by: player)

    await model.skip(itemID: bookmark.serverItemId, by: Self.skipInterval)

    #expect(sync.calls.contains(.startSession(itemID: "item-1", episodeID: nil)))
    #expect(player.intents.last == .seek(toGlobalOffset: 40 + Self.skipInterval))
  }

  @Test func retainedRewindClampsAtZero() async {
    let (model, player, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    let bookmark = Self.bookmark(itemID: "item-1")  // positionSeconds: 10, less than one skip interval
    bookmarkStore.push(bookmark)
    await Self.waitForDisplayState(model) { $0.displayedItem == bookmark }
    sync.stubStartSession(.success(Self.preparedPlayback(startPosition: 0)))

    await model.skip(itemID: bookmark.serverItemId, by: -Self.skipInterval)

    #expect(player.intents.last == .seek(toGlobalOffset: 0))
  }

  @Test func activeItemSkipsSynchronouslyWithoutPreparing() async {
    let (model, player, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    sync.stubStartSession(.success(Self.preparedPlayback(startPosition: 0)))
    await model.start(itemID: "item-1")
    let bookmark = Self.bookmark(itemID: "item-1")
    bookmarkStore.push(bookmark)
    await Self.waitForDisplayState(model) { $0.displayedItem == bookmark }
    let startCallCountBefore = Self.startSessionCount(sync.calls)

    await model.skip(itemID: bookmark.serverItemId, by: Self.skipInterval)

    let startCallCountAfter = Self.startSessionCount(sync.calls)
    #expect(startCallCountAfter == startCallCountBefore, "the already-active item never re-prepares")
    #expect(player.intents.last == .skip(by: Self.skipInterval))
  }

  /// `play` reaches a place past the end with an absolute seek, never the relative skip intent. A
  /// stored position can sit past the declared duration when that duration under-ran the real audio
  /// (the podcast case the duration correction covers). Routed as a skip, resuming such an episode
  /// would finish it and consume an Up Next row instead of playing it. The player may have seen the
  /// real length, and still be at the declared end, by the time the start returns.
  @Test(arguments: [false, true])
  func resumingAPositionPastTheDeclaredDurationSeeksRatherThanFinishing(lengthIsKnown: Bool) async throws {
    let (model, player, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    let bookmark = Self.bookmark(itemID: "item-1", positionSeconds: 118)
    bookmarkStore.push(bookmark)
    await Self.waitForDisplayState(model) { $0.displayedItem == bookmark }
    let prepared = Self.preparedPlayback(itemID: "item-1", startPosition: 118)
    sync.stubStartSession(.success(prepared))
    try Self.adoptLoad(of: prepared, at: 118, by: player)
    if lengthIsKnown {
      let item = try #require(player.state.item)
      player.state.item = PlayerItem(
        id: item.id, episodeID: item.episodeID,
        timeline: try #require(item.timeline.grown(toObservedLocalExtent: 130)), chapters: item.chapters,
        isStreaming: item.isStreaming)
    }

    await model.play(itemID: "item-1", episodeID: nil)

    #expect(player.intents.last == .seek(toGlobalOffset: 118))
    #expect(player.intents.contains { if case .skip = $0 { return true } else { return false } } == false)
  }

  /// The other entry point that carries a stored position: a history row, or a chapter row whose
  /// start was recorded against the pre-correction timeline. Same rule as `play`: absolute, so a
  /// position past the declared end is a place to resume, never a request to be finished.
  @Test func startOrSeekToAPositionPastTheDeclaredDurationNeverFinishesTheItem() async {
    let (model, player, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    let bookmark = Self.bookmark(itemID: "item-1")
    bookmarkStore.push(bookmark)
    await Self.waitForDisplayState(model) { $0.displayedItem == bookmark }
    sync.stubStartSession(.success(Self.preparedPlayback(itemID: "item-1", startPosition: 0)))

    await model.startOrSeek(itemID: "item-1", toGlobalOffset: 118)

    #expect(player.intents.last == .seek(toGlobalOffset: 118))
    #expect(player.intents.contains { if case .skip = $0 { return true } else { return false } } == false)
  }

  @Test func activePodcastSkipTargetsTheDisplayedEpisodeWhenBookmarkLagsOnASibling() async {
    let (model, player, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    let staleBookmark = Self.bookmark(itemID: "show-1", episodeID: "episode-a")
    bookmarkStore.push(staleBookmark)
    await Self.waitForDisplayState(model) { $0.displayedItem == staleBookmark }
    sync.stubStartSession(
      .success(Self.preparedPlayback(itemID: "show-1", episodeID: "episode-b", startPosition: 0)))
    await model.start(itemID: "show-1", episodeID: "episode-b")
    let startCount = Self.startSessionCount(sync.calls)

    await model.skip(
      itemID: "show-1", episodeID: "episode-b", by: Self.skipInterval)

    #expect(
      Self.startSessionCount(sync.calls) == startCount)
    #expect(player.intents.last == .skip(by: Self.skipInterval))
  }

  @Test func activeAudiobookSkipIgnoresAStalePodcastBookmarkForTheSameItem() async {
    let (model, player, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    let staleBookmark = Self.bookmark(itemID: "item-1", episodeID: "old-episode")
    bookmarkStore.push(staleBookmark)
    await Self.waitForDisplayState(model) { $0.displayedItem == staleBookmark }
    sync.stubStartSession(.success(Self.preparedPlayback(itemID: "item-1", startPosition: 0)))
    await model.start(itemID: "item-1", episodeID: nil)

    await model.skip(
      itemID: "item-1", episodeID: nil, by: Self.skipInterval)

    #expect(player.intents.last == .skip(by: Self.skipInterval))
  }

  @Test func skipTargetsTheDisplayedItemWhileADifferentPlayerItemIsStillLoaded() async {
    let (model, player, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    sync.stubStartSession(.success(Self.preparedPlayback(itemID: "item-a", startPosition: 0)))
    await model.start(itemID: "item-a")
    let bookmarkA = Self.bookmark(itemID: "item-a")
    bookmarkStore.push(bookmarkA)
    await Self.waitForDisplayState(model) { $0.displayedItem == bookmarkA }

    sync.holdStartSession()
    let startB = Task { await model.start(itemID: "item-b") }
    await sync.waitForCalls { $0.contains(.startSession(itemID: "item-b", episodeID: nil)) }

    #expect(model.activeItemID == "item-b", "the shell should already be displaying B")
    #expect(model.loadedItemID == "item-a", "PlayerCore still owns A until B preparation resolves")
    let intentsBeforeSkip = player.intents

    await model.skip(itemID: "item-b", by: Self.skipInterval)

    #expect(player.intents == intentsBeforeSkip, "a B skip must never seek or resume loaded item A")
    let startsForA = sync.calls.filter { $0 == .startSession(itemID: "item-a", episodeID: nil) }
    #expect(startsForA.count == 1, "the retained A bookmark must never cause A to restart")

    sync.releaseStartSession(with: .success(Self.preparedPlayback(itemID: "item-b", startPosition: 0)))
    await startB.value
    #expect(model.loadedItemID == "item-b")
  }

  /// Three rapid forward taps on a retained (not yet active) item must fold into exactly
  /// one `startSession` call and one seek of the accumulated total (+90), never three of either.
  @Test func repeatedTapsDuringPreparationCoalesceIntoOnePreparationAndOneAccumulatedSeek() async throws {
    let (model, player, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    let bookmark = Self.bookmark(itemID: "item-1")
    bookmarkStore.push(bookmark)
    await Self.waitForDisplayState(model) { $0.displayedItem == bookmark }
    sync.holdStartSession()

    let taskA = Task { await model.skip(itemID: bookmark.serverItemId, by: Self.skipInterval) }
    await sync.waitForCalls { $0.contains(.startSession(itemID: "item-1", episodeID: nil)) }

    let taskB = Task { await model.skip(itemID: bookmark.serverItemId, by: Self.skipInterval) }
    let taskC = Task { await model.skip(itemID: bookmark.serverItemId, by: Self.skipInterval) }
    await waitUntil {
      Self.startSessionCount(sync.calls) == 1
    }

    let prepared = Self.preparedPlayback(startPosition: bookmark.positionSeconds)
    try Self.adoptLoad(of: prepared, at: bookmark.positionSeconds, by: player)
    sync.releaseStartSession(with: .success(prepared))
    await taskA.value
    await taskB.value
    await taskC.value

    #expect(
      Self.startSessionCount(sync.calls) == 1,
      "three coalesced taps must prepare exactly once")
    let seekIntents = player.intents.filter {
      if case .seek = $0 { return true }
      return false
    }
    #expect(seekIntents == [.seek(toGlobalOffset: bookmark.positionSeconds + 3 * Self.skipInterval)])
  }

  @Test func failedPreparationLeavesTheRetainedItemAndReportsTheFailureOnce() async {
    let (model, player, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    let bookmark = Self.bookmark(itemID: "item-1")
    bookmarkStore.push(bookmark)
    await Self.waitForDisplayState(model) { $0.displayedItem == bookmark }
    sync.holdStartSession()

    let taskA = Task { await model.skip(itemID: bookmark.serverItemId, by: Self.skipInterval) }
    await sync.waitForCalls { $0.contains(.startSession(itemID: "item-1", episodeID: nil)) }
    let taskB = Task { await model.skip(itemID: bookmark.serverItemId, by: Self.skipInterval) }
    await waitUntil {
      Self.startSessionCount(sync.calls) == 1
    }

    sync.releaseStartSession(with: .failure(PlaybackCoordinatorError.unknownItem("item-1")))
    await taskA.value
    await taskB.value

    #expect(
      Self.startSessionCount(sync.calls) == 1,
      "a failed preparation must not be retried per coalesced tap")
    #expect(model.displayedItem == bookmark, "the retained item must survive a failed preparation")
    #expect(model.startFailureMessage != nil, "the failure is reported")
    #expect(
      player.intents.contains { if case .seek = $0 { return true } else { return false } } == false,
      "no seek may reach the player for a session that never opened")
  }
}
