import Foundation
import Persistence
import PlayerCore
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

/// A stream that went quiet and was paused before it recovered. Its item may be dead (an expired
/// stamped credential, a dropped connection), and AVFoundation reports nothing more than the
/// buffering it was in, so the next play prepares a fresh session rather than resuming the item.
/// Taken from a device report: buffering, pause, the engine's `ready` at rate 0, play, buffering.
extension PlaybackModelTests {

  @Test func playAfterPausingAStarvedStreamStartsAFreshSession() async {
    let (model, player, sync, _, _) = Self.makeModel()
    sync.stubStartSession(.success(Self.preparedPlayback(startPosition: 0)))
    await model.start(itemID: "item-1")
    await Self.pushPhases([.playing, .buffering, .paused], to: player, model: model)

    sync.stubStartSession(.success(Self.preparedPlayback(startPosition: 40)))
    model.togglePlayPause(itemID: "item-1")

    await sync.waitForCalls { Self.startSessionCount($0) == 2 }
    #expect(player.intents.contains(.toggle) == false)
    #expect(await waitUntil { Self.loadedItems(from: player.intents).count == 2 })
  }

  @Test func theFreshSessionIsTakenOnceNotOnEveryLaterPlay() async {
    let (model, player, sync, _, _) = Self.makeModel()
    sync.stubStartSession(.success(Self.preparedPlayback(startPosition: 0)))
    await model.start(itemID: "item-1")
    await Self.pushPhases([.playing, .buffering, .paused], to: player, model: model)

    #expect(model.resumeThroughFreshSessionIfNeeded())
    #expect(await waitUntil { Self.loadedItems(from: player.intents).count == 2 })
    #expect(model.resumeThroughFreshSessionIfNeeded() == false)
  }

  @Test func aSecondPlayWhileTheFreshSessionPreparesSharesIt() async {
    let (model, player, sync, _, _) = Self.makeModel()
    sync.stubStartSession(.success(Self.preparedPlayback(startPosition: 0)))
    await model.start(itemID: "item-1")
    await Self.pushPhases([.playing, .buffering, .paused], to: player, model: model)

    model.togglePlayPause(itemID: "item-1")
    model.togglePlayPause(itemID: "item-1")

    #expect(await waitUntil { Self.loadedItems(from: player.intents).count == 2 })
    #expect(Self.startSessionCount(sync.calls) == 2)
    #expect(player.intents.contains(.toggle) == false)
  }

  @Test func playOnAStreamPausedMidBufferStartsAFreshSession() async {
    let (model, player, sync, _, _) = Self.makeModel()
    sync.stubStartSession(.success(Self.preparedPlayback(startPosition: 0)))
    await model.start(itemID: "item-1")
    await Self.pushPhases([.playing, .buffering], to: player, model: model)
    player.state.isPlaybackIntended = false

    model.togglePlayPause(itemID: "item-1")

    #expect(await waitUntil { Self.loadedItems(from: player.intents).count == 2 })
    #expect(player.intents.contains(.toggle) == false)
  }

  @Test func playAfterARecoveredBufferResumesInPlace() async {
    let (model, player, sync, _, _) = Self.makeModel()
    sync.stubStartSession(.success(Self.preparedPlayback(startPosition: 0)))
    await model.start(itemID: "item-1")
    await Self.pushPhases([.playing, .buffering, .playing, .paused], to: player, model: model)

    model.togglePlayPause(itemID: "item-1")

    #expect(player.intents.last == .toggle)
    #expect(Self.startSessionCount(sync.calls) == 1)
  }

  @Test func playAfterPausingABufferingLocalFileResumesInPlace() async {
    let (model, player, sync, _, _) = Self.makeModel()
    sync.stubStartSession(.success(Self.preparedPlayback(startPosition: 0, source: .local)))
    await model.start(itemID: "item-1")
    await Self.pushPhases([.playing, .buffering, .paused], to: player, model: model)

    model.togglePlayPause(itemID: "item-1")

    #expect(player.intents.last == .toggle)
    #expect(Self.startSessionCount(sync.calls) == 1)
  }

  /// The player's play button, not only the banner's Retry, has to reach a stalled stream: a bare
  /// intent is refused by `PlayerReducer` there and the tap would do nothing.
  @Test func playOnAStalledStreamStartsAFreshSession() async {
    let (model, player, sync, _, _) = Self.makeModel()
    sync.stubStartSession(.success(Self.preparedPlayback(startPosition: 0)))
    await model.start(itemID: "item-1")
    await Self.pushPhases([.playing, .buffering, .stalled], to: player, model: model)

    sync.stubStartSession(.success(Self.preparedPlayback(startPosition: 40)))
    model.togglePlayPause(itemID: "item-1")

    await sync.waitForCalls { Self.startSessionCount($0) == 2 }
    #expect(player.intents.contains(.toggle) == false)
  }

  /// Pushes each phase as the next progress event and waits for the model to show it, so the
  /// model sees every transition in order.
  private static func pushPhases(
    _ phases: [PlayerPhase], to player: FakePlaybackControlling, model: PlaybackModel
  ) async {
    for (offset, phase) in phases.enumerated() {
      player.pushProgress(
        PlaybackProgressEvent(
          sequence: offset + 1, itemId: "item-1", phase: phase, currentTime: Double(offset + 10),
          listenedDelta: 0))
      let expected = PlaybackModel.mapPhase(phase)
      _ = await waitUntil { model.phase == expected }
    }
  }
}
