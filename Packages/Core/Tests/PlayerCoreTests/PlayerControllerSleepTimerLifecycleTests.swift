import TestSupport
import Testing

@testable import PlayerCore

/// The sleep timer across the controller's whole sequence: a countdown carried through the load
/// Up Next makes when an item ends, and a clock-time timer that keeps to the clock while paused.
@MainActor
@Suite struct PlayerControllerSleepTimerLifecycleTests {
  private static func item(id: String = "item-1", duration: Double = 10_000) -> PlayerItem {
    let timeline = try! PlaybackTimeline(tracks: [PlaybackTrack(index: 0, duration: duration)])
    return PlayerItem(id: id, timeline: timeline)
  }

  private struct Harness {
    let controller: PlayerController
    let engine: FakeAudioEngine
    let clock: ManualClock
  }

  /// Loaded, ready and playing at uptime 0, with a five-minute resume window.
  private static func playing(_ item: PlayerItem = item()) async -> Harness {
    let engine = FakeAudioEngine()
    let clock = ManualClock(now: 0)
    let preferences = FakePlaybackPreferences()
    preferences.sleepTimerResumeGraceSeconds = 300
    // A resume after a long pause would otherwise seek back and leave the player seeking, not
    // playing, so the countdown would stand still.
    preferences.smartRewindEnabled = false
    let controller = PlayerController(engine: engine, clock: clock, preferences: preferences)
    var events = controller.progressEvents.makeAsyncIterator()
    controller.send(.load(item: item, initialGlobalPosition: 0, rate: 1.0))
    _ = await events.next()  // preparing
    engine.emit(.ready(generation: 1))
    _ = await events.next()  // ready — the listener task has applied it
    controller.send(.play)
    return Harness(controller: controller, engine: engine, clock: clock)
  }

  /// Lets `seconds` pass, then sends an intent that steps the sleep timer and changes nothing
  /// else (the rate it already has).
  private static func pass(_ harness: Harness, seconds: Double) {
    harness.clock.advance(by: seconds)
    harness.controller.send(.setRate(1.0))
  }

  /// What `PlaybackModel` does at a natural end with a row queued: the item finishes, which
  /// drops the play intent, and the next row is loaded, readied and played.
  private static func advanceUpNext(_ harness: Harness, to next: PlayerItem, generation: Int) async {
    var events = harness.controller.progressEvents.makeAsyncIterator()
    harness.engine.emit(.trackFinished(generation: generation - 1))
    while let event = await events.next(), event.phase != .ended {}
    #expect(harness.controller.state.isPlaybackIntended == false)
    harness.controller.send(.load(item: next, initialGlobalPosition: 0, rate: 1.0))
    harness.engine.emit(.ready(generation: generation))
    while let event = await events.next(), event.phase != .ready {}
    harness.controller.send(.play)
  }

  // MARK: - A countdown across Up Next (F1)

  @Test func aCountdownKeepsCountingIntoTheNextQueuedItem() async {
    let harness = await Self.playing(Self.item(duration: 600))
    harness.controller.send(.setSleepTimer(.thirtyMinutes))
    Self.pass(harness, seconds: 600)

    await Self.advanceUpNext(harness, to: Self.item(id: "item-2"), generation: 2)

    #expect(harness.controller.state.item?.id == "item-2")
    #expect(harness.controller.quickActionsSleepTimer.mode == .countdown(remainingSeconds: 1_200))
    #expect(harness.controller.quickActionsSleepTimer.restartedOnResume == false)

    Self.pass(harness, seconds: 1_200)
    #expect(harness.controller.state.isPlaybackIntended == false, "the carried timer still fires")
  }

  /// The carry must not pass through `.setSleepTimer`, which would make the remainder the choice
  /// a quick resume restarts.
  @Test func aCarriedCountdownRestartsAtTheLengthOriginallyChosen() async {
    let harness = await Self.playing(Self.item(duration: 600))
    harness.controller.send(.setSleepTimer(.thirtyMinutes))
    Self.pass(harness, seconds: 600)
    await Self.advanceUpNext(harness, to: Self.item(id: "item-2"), generation: 2)
    Self.pass(harness, seconds: 1_200)

    harness.controller.send(.play)

    #expect(harness.controller.quickActionsSleepTimer.mode == .countdown(remainingSeconds: 1_800))
    #expect(harness.controller.quickActionsSleepTimer.restartedOnResume)
  }

  // MARK: - A clock-time timer (F3)

  @Test func aClockTimeTimerCountsTimeSpentPaused() async {
    let harness = await Self.playing()
    harness.controller.send(.setSleepTimer(.untilClockTime(secondsFromNow: 1_800)))
    #expect(harness.controller.quickActionsSleepTimer.stopsAtClockTime)
    #expect(harness.controller.quickActionsSleepTimer.configuredSeconds == nil)

    Self.pass(harness, seconds: 600)
    harness.controller.send(.pause)
    harness.clock.advance(by: 600)
    harness.controller.send(.play)

    #expect(harness.controller.quickActionsSleepTimer.mode == .countdown(remainingSeconds: 600))
    Self.pass(harness, seconds: 600)
    #expect(harness.controller.state.isPlaybackIntended == false)
  }

  /// Uptime stops while the phone sleeps; a time of day does not.
  @Test func aClockTimeTimerCountsTimeTheDeviceSpentAsleep() async {
    let harness = await Self.playing()
    harness.controller.send(.setSleepTimer(.untilClockTime(secondsFromNow: 1_800)))
    harness.controller.send(.pause)

    harness.clock.sleepDevice(for: 1_500)
    harness.controller.send(.play)

    #expect(harness.controller.quickActionsSleepTimer.mode == .countdown(remainingSeconds: 300))
  }

  @Test func aClockTimePassedWhilePausedIsGoneOnResume() async {
    let harness = await Self.playing()
    harness.controller.send(.setSleepTimer(.untilClockTime(secondsFromNow: 1_800)))
    Self.pass(harness, seconds: 300)
    harness.controller.send(.pause)

    harness.clock.sleepDevice(for: 8 * 60 * 60)
    harness.controller.send(.play)

    #expect(harness.controller.state.isPlaybackIntended)
    #expect(harness.controller.quickActionsSleepTimer.mode == .off)
  }

  @Test func aClockTimeTimerFadesOverItsLastSeconds() async {
    let harness = await Self.playing()
    harness.controller.send(.setSleepTimer(.untilClockTime(secondsFromNow: 60)))

    Self.pass(harness, seconds: 55)

    #expect(harness.engine.setVolumeCalls.last == SleepTimerFade.volume(remainingSeconds: 5))
  }

  @Test func extendingAClockTimeTimerMovesItsDeadline() async {
    let harness = await Self.playing()
    harness.controller.send(.setSleepTimer(.untilClockTime(secondsFromNow: 600)))
    harness.controller.send(.extendSleepTimer(by: 900))
    harness.controller.send(.pause)

    harness.clock.advance(by: 1_000)
    harness.controller.send(.play)

    #expect(harness.controller.quickActionsSleepTimer.mode == .countdown(remainingSeconds: 500))
    #expect(harness.controller.quickActionsSleepTimer.stopsAtClockTime)
  }

  /// The time of day has passed by any resume, so the restart is the length it was set with.
  @Test func aClockTimeTimerThatStoppedPlaybackRestartsAsACountdown() async {
    let harness = await Self.playing()
    harness.controller.send(.setSleepTimer(.untilClockTime(secondsFromNow: 1_200)))
    Self.pass(harness, seconds: 1_200)
    #expect(harness.controller.state.isPlaybackIntended == false)

    harness.controller.send(.play)

    let timer = harness.controller.quickActionsSleepTimer
    #expect(timer.mode == .countdown(remainingSeconds: 1_200))
    #expect(timer.stopsAtClockTime == false)
  }

  @Test func choosingAnotherTimerForgetsTheDeadline() async {
    let harness = await Self.playing()
    harness.controller.send(.setSleepTimer(.untilClockTime(secondsFromNow: 600)))
    harness.controller.send(.setSleepTimer(.fifteenMinutes))
    harness.controller.send(.pause)

    harness.clock.advance(by: 3_600)
    harness.controller.send(.play)

    #expect(harness.controller.quickActionsSleepTimer.mode == .countdown(remainingSeconds: 900))
  }

  // MARK: - Turning the timer off

  /// A Focus timer reads this to tell a listener's Turn Off from a timer that ran out.
  @Test func turningTheTimerOffIsCountedAndATimerRunningOutIsNot() async {
    let harness = await Self.playing()
    harness.controller.send(.setSleepTimer(.custom(seconds: 60)))
    Self.pass(harness, seconds: 61)
    #expect(harness.controller.state.sleepTimer == .off)
    #expect(harness.controller.state.isPlaybackIntended == false)
    #expect(harness.controller.sleepTimerTurnOffCount == 0)

    harness.controller.send(.setSleepTimer(.fifteenMinutes))
    harness.controller.send(.setSleepTimer(.off))

    #expect(harness.controller.sleepTimerTurnOffCount == 1)
  }

  // MARK: - The timer that stopped playback

  @Test func aTimerThatStopsPlaybackIsOfferedAgain() async {
    let harness = await Self.playing()
    harness.controller.send(.setSleepTimer(.custom(seconds: 60)))

    Self.pass(harness, seconds: 61)

    #expect(harness.controller.sleepTimerEnding == SleepTimerEnding(choice: .custom(seconds: 60), endedAt: 61))
  }

  @Test func theOfferGoesWhenPlaybackResumes() async {
    let harness = await Self.playing()
    harness.controller.send(.setSleepTimer(.custom(seconds: 60)))
    Self.pass(harness, seconds: 61)

    harness.controller.send(.play)

    #expect(harness.controller.sleepTimerEnding == nil)
  }

  @Test func theOfferGoesWhenATimerIsChosen() async {
    let harness = await Self.playing()
    harness.controller.send(.setSleepTimer(.custom(seconds: 60)))
    Self.pass(harness, seconds: 61)

    harness.controller.send(.setSleepTimer(.thirtyMinutes))

    #expect(harness.controller.sleepTimerEnding == nil)
  }

  @Test func aTimerTurnedOffIsNotOffered() async {
    let harness = await Self.playing()
    harness.controller.send(.setSleepTimer(.custom(seconds: 60)))

    harness.controller.send(.setSleepTimer(.off))
    Self.pass(harness, seconds: 61)

    #expect(harness.controller.sleepTimerEnding == nil)
  }
}
