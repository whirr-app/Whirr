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
