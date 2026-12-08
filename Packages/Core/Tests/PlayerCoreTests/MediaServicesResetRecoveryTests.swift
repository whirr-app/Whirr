import Foundation
import TestSupport
import Testing

@testable import PlayerCore

/// When iOS resets its media services, every player object dies silently. The adapter reports it
/// as a `mediaServicesReset` failure; the controller must reload the item where it was, and play
/// again only if the listener meant it to be playing, so the reset is never a dead play button.
@MainActor
@Suite struct MediaServicesResetRecoveryTests {

  private static func singleTrackItem(duration: Double = 100) -> PlayerItem {
    let timeline = try! PlaybackTimeline(tracks: [PlaybackTrack(index: 0, duration: duration)])
    return PlayerItem(id: "item-1", timeline: timeline)
  }

  private static func loadReady(_ controller: PlayerController, engine: FakeAudioEngine) async {
    controller.send(.load(item: singleTrackItem(), initialGlobalPosition: 0, rate: 1.0))
    engine.emit(.ready(generation: 1))
    #expect(await waitUntil { controller.state.phase == .ready })
  }

  @Test func resetWhilePlayingReloadsAtThePositionAndPlaysAgain() async {
    let engine = FakeAudioEngine()
    let controller = PlayerController(engine: engine, clock: ManualClock(now: 0))
    await Self.loadReady(controller, engine: engine)
    controller.send(.play)
    engine.emit(.positionUpdated(generation: 1, localOffset: 40))
    #expect(await waitUntil { controller.state.globalPosition == 40 })
    let playsBeforeReset = engine.playCallCount

    engine.emit(.failed(generation: 1, .mediaServicesReset))

    #expect(await waitUntil { engine.loadCalls.count == 2 })
    #expect(engine.loadCalls.last?.generation == 2)
    #expect(engine.loadCalls.last?.localOffset == 40)
    engine.emit(.ready(generation: 2))
    #expect(await waitUntil { engine.playCallCount > playsBeforeReset })
    #expect(controller.state.isPlaybackIntended)
  }

  @Test func resetWhilePausedReloadsWithoutPlaying() async {
    let engine = FakeAudioEngine()
    let controller = PlayerController(engine: engine, clock: ManualClock(now: 0))
    await Self.loadReady(controller, engine: engine)

    engine.emit(.failed(generation: 1, .mediaServicesReset))

    #expect(await waitUntil { engine.loadCalls.count == 2 })
    engine.emit(.ready(generation: 2))
    #expect(await waitUntil { controller.state.phase == .ready })
    #expect(engine.playCallCount == 0)
  }

  @Test func resetFromADisplacedGenerationIsIgnored() async {
    let engine = FakeAudioEngine()
    let controller = PlayerController(engine: engine, clock: ManualClock(now: 0))
    await Self.loadReady(controller, engine: engine)
    controller.send(.load(item: Self.singleTrackItem(), initialGlobalPosition: 10, rate: 1.0))
    #expect(await waitUntil { engine.loadCalls.count == 2 })

    engine.emit(.failed(generation: 1, .mediaServicesReset))
    engine.emit(.ready(generation: 2))

    #expect(await waitUntil { controller.state.phase == .ready })
    #expect(engine.loadCalls.count == 2)
  }

  @Test func ordinaryFailureStillWaitsForTheListener() async {
    let engine = FakeAudioEngine()
    let controller = PlayerController(engine: engine, clock: ManualClock(now: 0))
    await Self.loadReady(controller, engine: engine)
    let transient = AudioEngineFailure(isRecoverable: true, message: "timed out")

    engine.emit(.failed(generation: 1, transient))

    #expect(await waitUntil { controller.state.phase == .failed(transient) })
    #expect(engine.loadCalls.count == 1)
  }
}
