import AVFoundation
import PlayerCore
import Testing

@testable import Whirr

/// A load's positioning seek whose completion never arrives. The item still plays from the target,
/// so a tick that reads at the target is taken as the landing; otherwise the playhead would stay
/// frozen for as long as the audio plays.
@MainActor
@Suite("AVQueuePlayerAudioEngine positioning recovery", .timeLimit(.minutes(1)))
struct AVAudioEnginePositioningRecoveryTests {
  private static let target = 6_848.0

  private func loadedAtTarget() -> (
    engine: AVQueuePlayerAudioEngine, queue: FakeQueuePlayer, factory: FakeItemFactory
  ) {
    let queue = FakeQueuePlayer()
    let factory = FakeItemFactory()
    factory.deferSeekCompletions = true
    let engine = AVQueuePlayerAudioEngine(
      queuePlayer: queue, itemFactory: factory,
      session: AudioSessionConfigurator(session: FakeAudioSessionControlling()))
    engine.configure(tracks: [PlaybackTrackResource(trackIndex: 0, url: URL(string: "https://example.com/0.mp3")!)])
    engine.load(
      track: PlaybackTrack(index: 0, duration: 32_099), localOffset: Self.target, rate: 1.0, generation: 1)
    engine.play()
    return (engine, queue, factory)
  }

  private static func time(_ seconds: Double) -> CMTime {
    CMTime(seconds: seconds, preferredTimescale: 600)
  }

  @Test("a tick at the target ends a positioning wait whose seek never completed")
  func aTickAtTheTargetEndsTheWait() async {
    let (engine, queue, _) = loadedAtTarget()
    var iterator = engine.events.makeAsyncIterator()

    queue.simulatePeriodicTime(Self.time(Self.target + 0.5))

    #expect(await iterator.next() == .positionUpdated(generation: 1, localOffset: Self.target + 0.5))
  }

  @Test("ticks keep flowing after the wait is ended by a landing")
  func ticksFlowAfterALanding() async {
    let (engine, queue, _) = loadedAtTarget()
    var iterator = engine.events.makeAsyncIterator()

    queue.simulatePeriodicTime(Self.time(Self.target + 0.5))
    queue.simulatePeriodicTime(Self.time(Self.target + 600))

    #expect(await iterator.next() == .positionUpdated(generation: 1, localOffset: Self.target + 0.5))
    #expect(await iterator.next() == .positionUpdated(generation: 1, localOffset: Self.target + 600))
  }

  @Test("the fresh item's zero clock is still withheld")
  func aTickAtZeroIsStillWithheld() async {
    let (engine, queue, factory) = loadedAtTarget()
    var iterator = engine.events.makeAsyncIterator()

    queue.simulatePeriodicTime(Self.time(0))
    queue.simulatePeriodicTime(Self.time(0.5))
    factory.madeItems[0].completePendingSeeks()
    queue.simulatePeriodicTime(Self.time(Self.target + 1))

    #expect(await iterator.next() == .positionUpdated(generation: 1, localOffset: Self.target + 1))
  }

  @Test("a tick far past the target is not taken as the landing")
  func aTickFarPastTheTargetIsWithheld() async {
    let (engine, queue, factory) = loadedAtTarget()
    var iterator = engine.events.makeAsyncIterator()

    queue.simulatePeriodicTime(Self.time(Self.target + 60))
    factory.madeItems[0].completePendingSeeks()
    queue.simulatePeriodicTime(Self.time(Self.target + 1))

    #expect(await iterator.next() == .positionUpdated(generation: 1, localOffset: Self.target + 1))
  }

  // MARK: - Seeks in the playing file

  /// Playing at 100, with its load landed.
  private func playingAt100() -> (engine: AVQueuePlayerAudioEngine, queue: FakeQueuePlayer, item: FakePlayerItemHandle)
  {
    let (engine, queue, factory) = loadedAtTarget()
    factory.madeItems[0].completePendingSeeks()
    queue.simulatePeriodicTime(Self.time(100))
    return (engine, queue, factory.madeItems[0])
  }

  @Test("a seek overtaken by another says nothing when it completes")
  func aSupersededSeekIsSilent() async {
    let (engine, queue, item) = playingAt100()
    var iterator = engine.events.makeAsyncIterator()
    item.isReady = true

    engine.seek(toLocalOffset: 130)
    engine.seek(toLocalOffset: 160)
    item.completePendingSeeks()
    queue.simulatePeriodicTime(Self.time(160.5))

    #expect(await iterator.next() == .positionUpdated(generation: 1, localOffset: 100))
    #expect(await iterator.next() == .ready(generation: 1))
    #expect(await iterator.next() == .positionUpdated(generation: 1, localOffset: 160.5), "one ready, not two")
  }

  @Test("the place a short skip back is leaving is not taken as its landing")
  func theOldClockIsNotTheLanding() async {
    let (engine, queue, item) = playingAt100()
    var iterator = engine.events.makeAsyncIterator()

    engine.seek(toLocalOffset: 90)
    queue.simulatePeriodicTime(Self.time(100.5))
    item.completePendingSeeks()
    queue.simulatePeriodicTime(Self.time(90.5))

    #expect(await iterator.next() == .positionUpdated(generation: 1, localOffset: 100))
    #expect(await iterator.next() == .positionUpdated(generation: 1, localOffset: 90.5))
  }

  @Test("a short skip back before anything has played is not undone by the old clock")
  func theLoadedPlaceIsNotTheLanding() async {
    let (engine, queue, factory) = loadedAtTarget()
    var iterator = engine.events.makeAsyncIterator()
    factory.madeItems[0].completePendingSeeks()

    engine.seek(toLocalOffset: Self.target - 5)
    queue.simulatePeriodicTime(Self.time(Self.target))
    factory.madeItems[0].completePendingSeeks()
    queue.simulatePeriodicTime(Self.time(Self.target - 5))

    #expect(await iterator.next() == .positionUpdated(generation: 1, localOffset: Self.target - 5))
  }

  @Test("a short skip back just after an intro is passed over is not undone by the old clock")
  func theEndOfTheIntroIsNotTheLanding() async {
    let (engine, queue, factory) = loadedAtTarget()
    var iterator = engine.events.makeAsyncIterator()
    factory.madeItems[0].completePendingSeeks()
    engine.positionAfterIntro(at: Self.target + 45) { _ in }
    factory.madeItems[0].completePendingSeeks()

    engine.seek(toLocalOffset: Self.target + 40)
    queue.simulatePeriodicTime(Self.time(Self.target + 45))
    factory.madeItems[0].completePendingSeeks()
    queue.simulatePeriodicTime(Self.time(Self.target + 40.5))

    #expect(await iterator.next() == .positionUpdated(generation: 1, localOffset: Self.target + 40.5))
  }

  @Test("a second skip back is not undone by a clock just short of where the first landed")
  func aClockJustShortOfTheLastLandingIsNotTheNext() async {
    let (engine, queue, item) = playingAt100()
    var iterator = engine.events.makeAsyncIterator()

    engine.seek(toLocalOffset: 90)
    item.completePendingSeeks()
    engine.seek(toLocalOffset: 80)
    queue.simulatePeriodicTime(Self.time(89.99))
    item.completePendingSeeks()
    queue.simulatePeriodicTime(Self.time(80.5))

    #expect(await iterator.next() == .positionUpdated(generation: 1, localOffset: 100))
    #expect(await iterator.next() == .positionUpdated(generation: 1, localOffset: 80.5))
  }

  @Test("a skip back whose completion never arrives does not freeze the playhead", arguments: [99.0, 105])
  func aLostCompletionDoesNotFreezeThePlayhead(firstTick: Double) async {
    let (engine, queue, _) = playingAt100()
    var iterator = engine.events.makeAsyncIterator()

    engine.seek(toLocalOffset: 97)
    queue.simulatePeriodicTime(Self.time(firstTick))

    #expect(await iterator.next() == .positionUpdated(generation: 1, localOffset: 100))
    #expect(await iterator.next() == .positionUpdated(generation: 1, localOffset: firstTick))
  }

  @Test("a seek that lands before its audio has arrived is still waiting", arguments: [true, false])
  func aLandingWithoutAudioIsStillWaiting(isPlaying: Bool) async {
    let (engine, queue, item) = playingAt100()
    var iterator = engine.events.makeAsyncIterator()
    item.isReady = true

    engine.seek(toLocalOffset: 130)
    queue.simulateBuffering(true)
    if isPlaying == false { engine.pause() }
    item.completePendingSeeks()
    queue.simulateBuffering(false)

    #expect(await iterator.next() == .positionUpdated(generation: 1, localOffset: 100))
    #expect(await iterator.next() == .buffering(generation: 1))
    #expect(await iterator.next() == .ready(generation: 1))
    if isPlaying { #expect(await iterator.next() == .buffering(generation: 1)) }
    #expect(await iterator.next() == .ready(generation: 1))
  }

  // MARK: - The heartbeat's resume

  @Test("a player that has stopped is not started by the heartbeat's resume")
  func aStoppedPlayerIsNotStarted() {
    let (engine, queue, _) = loadedAtTarget()
    queue.pause()  // AVPlayer stopped on its own; nothing told the engine
    let plays = queue.playCallCount

    engine.resumeIfRunning()

    #expect(queue.playCallCount == plays)
    #expect(queue.rate == 0, "no sound from silence")
  }

  @Test("a running player that lost its play request reports positions again")
  func aRunningPlayerIsAskedAgain() async {
    let (engine, queue, factory) = loadedAtTarget()
    factory.madeItems[0].completePendingSeeks()
    engine.pause()
    queue.rate = 1  // still audible, though the engine believes it paused
    var iterator = engine.events.makeAsyncIterator()

    engine.resumeIfRunning()
    queue.simulatePeriodicTime(Self.time(Self.target + 30))

    #expect(await iterator.next() == .positionUpdated(generation: 1, localOffset: Self.target + 30))
  }
}
