import TestSupport
import Testing

@testable import PlayerCore

/// The controller's own heartbeat while audio plays: it steps the sleep timer when no engine event
/// arrives, and asks a silent engine to play again. The night it was written for, the engine went
/// quiet for 44 minutes after a cold resume under a Sleep Focus, so the playhead froze and a
/// 25-minute timer never fired.
@MainActor
@Suite struct PlayerControllerHeartbeatTests {
  private static func item() -> PlayerItem {
    let timeline = try! PlaybackTimeline(tracks: [PlaybackTrack(index: 0, duration: 32_099)])
    return PlayerItem(id: "item-1", timeline: timeline)
  }

  @MainActor private struct Harness {
    let controller: PlayerController
    let engine: FakeAudioEngine
    let clock: ManualClock
    let heartbeat: FakePlayerStallScheduler

    /// The token of the heartbeat the controller has armed, if one is pending.
    var armedToken: Int? { heartbeat.scheduleCalls.last?.token }

    /// Lets `seconds` pass with no engine event, then delivers the armed heartbeat.
    func beat(after seconds: Double) async {
      clock.advance(by: seconds)
      guard let token = armedToken else { return }
      let calls = heartbeat.scheduleCalls.count
      let pauses = engine.pauseCallCount
      let resumes = engine.resumeIfRunningCallCount
      heartbeat.fire(token: token)
      // The controller re-arms after every beat while playing; otherwise a beat that paused or
      // played has visibly landed.
      _ = await awaitCondition("the heartbeat lands") {
        heartbeat.scheduleCalls.count > calls || engine.pauseCallCount > pauses
          || engine.resumeIfRunningCallCount > resumes
      }
    }
  }

  /// Resumed cold at 6848 s, the seek landed and one tick heard, as on the night.
  private static func playing() async -> Harness {
    let engine = FakeAudioEngine()
    let clock = ManualClock(now: 0)
    let preferences = FakePlaybackPreferences()
    preferences.smartRewindEnabled = false
    let heartbeat = FakePlayerStallScheduler()
    let controller = PlayerController(
      engine: engine, clock: clock, preferences: preferences, heartbeatScheduler: heartbeat)
    var events = controller.progressEvents.makeAsyncIterator()
    controller.send(.load(item: item(), initialGlobalPosition: 6_848, rate: 1.0))
    _ = await events.next()  // preparing
    controller.send(.play)
    engine.emit(.ready(generation: 1))
    _ = await events.next()  // playing
    clock.advance(by: 0.5)
    engine.emit(.positionUpdated(generation: 1, localOffset: 6_848.5))
    _ = await events.next()
    return Harness(controller: controller, engine: engine, clock: clock, heartbeat: heartbeat)
  }

  @Test func aCountdownFiresOnTheHeartbeatWhenTheEngineFallsSilent() async {
    let harness = await Self.playing()
    harness.controller.send(.setSleepTimer(.custom(seconds: 25 * 60)))

    var waited: Double = 0
    while harness.controller.state.isPlaybackIntended, waited < 30 * 60 {
      await harness.beat(after: PlayerController.heartbeatInterval)
      waited += PlayerController.heartbeatInterval
    }

    #expect(harness.controller.state.isPlaybackIntended == false, "the timer fired without engine events")
    #expect(harness.engine.pauseCallCount == 1)
    #expect(waited >= 25 * 60 && waited <= 25 * 60 + PlayerController.heartbeatInterval)
  }

  @Test func aSilentEngineIsAskedToPlayAgain() async {
    let harness = await Self.playing()
    let plays = harness.engine.playCallCount

    await harness.beat(after: PlayerController.heartbeatInterval)
    #expect(harness.engine.resumeIfRunningCallCount == 0, "one quiet beat is not yet silence")

    await harness.beat(after: PlayerController.engineSilenceLimit)
    #expect(harness.engine.resumeIfRunningCallCount == 1)

    await harness.beat(after: PlayerController.heartbeatInterval)
    #expect(harness.engine.resumeIfRunningCallCount == 1, "asked once, then given time to answer")
    #expect(harness.engine.playCallCount == plays, "never a plain play: that could start sound from silence")
  }

  @Test func aSilentEngineIsAskedAgainOnlyAfterTheRetryInterval() async {
    let harness = await Self.playing()
    await harness.beat(after: PlayerController.engineSilenceLimit)
    #expect(harness.engine.resumeIfRunningCallCount == 1)

    await harness.beat(after: PlayerController.playReassertInterval)

    #expect(harness.engine.resumeIfRunningCallCount == 2)
  }

  @Test func anEngineThatKeepsTickingIsLeftAlone() async {
    let harness = await Self.playing()
    let plays = harness.engine.playCallCount
    var position = 6_848.5

    for _ in 0..<10 {
      for _ in 0..<10 {
        harness.clock.advance(by: 0.5)
        position += 0.5
        harness.engine.emit(.positionUpdated(generation: 1, localOffset: position))
      }
      let target = position
      _ = await awaitCondition("the ticks are applied") { harness.controller.state.globalPosition == target }
      await harness.beat(after: 0)
    }

    #expect(harness.engine.playCallCount == plays)
    #expect(harness.engine.resumeIfRunningCallCount == 0)
    #expect(harness.controller.state.globalPosition == position)
  }

  @Test func theHeartbeatRunsOnlyWhilePlaying() async {
    let harness = await Self.playing()
    #expect(harness.armedToken != nil, "armed on entering playing")
    let cancels = harness.heartbeat.cancelCallCount

    harness.controller.send(.pause)

    #expect(harness.heartbeat.cancelCallCount == cancels + 1)
    let token = harness.armedToken
    harness.clock.advance(by: 60)
    harness.heartbeat.fire(token: token ?? 0)
    await awaitQuiescence("a stale beat") { "\(harness.engine.resumeIfRunningCallCount)" }
    #expect(harness.engine.resumeIfRunningCallCount == 0, "a beat after pausing is stale and asks nothing")
  }
}
