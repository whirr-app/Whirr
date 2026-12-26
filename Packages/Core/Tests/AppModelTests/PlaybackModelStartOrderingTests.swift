import TestSupport
import Testing

@testable import AppModel

extension PlaybackModelTests {
  @Test(arguments: [false, true])
  func newerBookSupersedesWaitingStart(denied: Bool) async {
    let (model, player, sync, _, _) = Self.makeModel()
    let gate = TestGate<Void>(label: "authorization A")
    gate.hold()
    model.authorizePlaybackStart = { id, _ in
      if id == "A" {
        await gate.pass()
        if denied { return .denied(message: "stale") }
      }
      return .allowed(position: nil)
    }
    let first = Task { await model.start(itemID: "A") }
    await waitUntil { gate.parkedCount == 1 }
    sync.stubStartSession(.success(Self.preparedPlayback(itemID: "B", startPosition: 0)))
    await model.start(itemID: "B")
    let before = player.intents
    sync.stubStartSession(.success(Self.preparedPlayback(itemID: "A", startPosition: 0)))
    gate.release()
    await first.value

    #expect(model.loadedItemID == "B")
    #expect(model.startFailure == nil)
    #expect(player.intents == before)
  }

  @Test(arguments: [false, true])
  func teardownSupersedesWaitingStart(close: Bool) async {
    let (model, player, sync, _, _) = await Self.makeStartedModel()
    let gate = TestGate<Void>(label: "authorization A")
    gate.hold()
    model.authorizePlaybackStart = { _, _ in
      await gate.pass()
      return .allowed(position: nil)
    }
    let first = Task { await model.start(itemID: "A") }
    await waitUntil { gate.parkedCount == 1 }
    if close { await model.close() } else { await model.stop() }
    let before = player.intents
    sync.stubStartSession(.success(Self.preparedPlayback(itemID: "A", startPosition: 0)))
    gate.release()
    await first.value

    #expect(model.loadedItemID == nil)
    #expect(player.intents == before)
  }

  @Test func onlyLatestOfTwoWaitingStartsForSameBookPlays() async {
    let (model, player, sync, _, _) = Self.makeModel()
    let gate = TestGate<Void>(label: "repeat authorization")
    gate.hold()
    model.authorizePlaybackStart = { _, _ in
      await gate.pass()
      return .allowed(position: nil)
    }
    let first = Task { await model.start(itemID: "A") }
    await waitUntil { gate.parkedCount == 1 }
    let second = Task { await model.start(itemID: "A") }
    await waitUntil { gate.parkedCount == 2 }
    sync.stubStartSession(.success(Self.preparedPlayback(itemID: "A", startPosition: 0)))
    gate.releaseNext()
    await first.value
    #expect(player.intents.isEmpty)
    gate.release()
    await second.value
    #expect(model.loadedItemID == "A")
    #expect(player.intents.filter { $0 == .play }.count == 1)
    #expect(player.intents.count { if case .load = $0 { true } else { false } } == 1)
  }

  @Test(arguments: [PlaybackStartFailure.Origin.queueAdvance, .listAdvance, .requested])
  func pausedStartLeavesWaitingPlayStanding(origin: PlaybackStartFailure.Origin) async {
    let (model, player, sync, _, _) = Self.makeModel()
    let gate = TestGate<Void>(label: "authorization A")
    gate.hold()
    model.authorizePlaybackStart = { id, _ in
      if id == "A" { await gate.pass() }
      return .allowed(position: nil)
    }
    let tapped = Task { await model.start(itemID: "A") }
    await waitUntil { gate.parkedCount == 1 }
    // A continuation or restore loading paused is not the listener's choice, so it must not
    // supersede the Play they are still waiting on.
    sync.stubStartSession(.success(Self.preparedPlayback(itemID: "B", startPosition: 0)))
    await model.start(
      itemID: "B", episodeID: nil, fromStart: false, origin: origin, forceFreshSession: false,
      expectedGeneration: model.playbackGeneration, playAfterStart: false)
    let before = player.intents.count
    sync.stubStartSession(.success(Self.preparedPlayback(itemID: "A", startPosition: 0)))
    gate.release()
    await tapped.value

    #expect(model.loadedItemID == "A")
    #expect(player.intents.dropFirst(before).contains(.play))
  }

  @Test func closeSupersedesOnlyStartsMadeBeforeIt() async {
    let (model, player, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    sync.stubStartSession(.success(Self.preparedPlayback(startPosition: 0)))
    await model.start(itemID: "item-1")
    let gate = TestGate<Void>(label: "authorization B")
    gate.hold()
    model.authorizePlaybackStart = { id, _ in
      if id == "B" { await gate.pass() }
      return .allowed(position: nil)
    }
    bookmarkStore.clearBookmarkGate.hold()
    let closing = Task { await model.close() }
    await bookmarkStore.clearBookmarkGate.waitUntilParked()
    let tapped = Task { await model.start(itemID: "B") }
    await waitUntil { gate.parkedCount == 1 }
    bookmarkStore.clearBookmarkGate.release()
    await closing.value
    let before = player.intents.count
    sync.stubStartSession(.success(Self.preparedPlayback(itemID: "B", startPosition: 0)))
    gate.release()
    await tapped.value

    #expect(model.loadedItemID == "B")
    #expect(player.intents.dropFirst(before).contains(.play))
  }

  @Test func interruptionResumeOfDeadStreamLeavesWaitingPlayStanding() async {
    let (model, player, sync, _, _) = Self.makeModel()
    sync.stubStartSession(.success(Self.preparedPlayback(startPosition: 0)))
    await model.start(itemID: "item-1")
    await Self.pushPhases([.playing, .buffering, .paused], to: player, model: model)
    let gate = TestGate<Void>(label: "authorization B")
    gate.hold()
    model.authorizePlaybackStart = { id, _ in
      if id == "B" { await gate.pass() }
      return .allowed(position: nil)
    }
    let tapped = Task { await model.start(itemID: "B") }
    await waitUntil { gate.parkedCount == 1 }

    // The call ends and the system resumes the starved stream; the listener chose B meanwhile.
    #expect(model.resumeThroughFreshSessionIfNeeded(supersedingWaitingStarts: false))
    await model.stalledRecoveryTask?.value
    let before = player.intents.count
    sync.stubStartSession(.success(Self.preparedPlayback(itemID: "B", startPosition: 0)))
    gate.release()
    await tapped.value

    #expect(model.loadedItemID == "B")
    #expect(player.intents.dropFirst(before).contains(.play))
  }
}
