import AVFoundation
import PlayerCore
import Testing

@testable import Whirr

/// A media-services reset kills the `AVQueuePlayer` and every item on it. The adapter must leave the
/// dead player, take a fresh one, and report the loaded item so `PlayerController` reloads it.
@MainActor
@Suite("AVQueuePlayerAudioEngine media services reset")
struct AVAudioEngineMediaResetTests {

  private func makeSUT() -> (engine: AVQueuePlayerAudioEngine, queue: FakeQueuePlayer, factory: FakeItemFactory) {
    let queue = FakeQueuePlayer()
    let factory = FakeItemFactory()
    let engine = AVQueuePlayerAudioEngine(
      queuePlayer: queue, itemFactory: factory,
      session: AudioSessionConfigurator(session: FakeAudioSessionControlling()))
    engine.configure(tracks: [PlaybackTrackResource(trackIndex: 0, url: URL(string: "https://example.com/0.mp3")!)])
    return (engine, queue, factory)
  }

  private func nextFailure(
    _ iterator: inout AsyncStream<AudioEngineEvent>.AsyncIterator
  ) async -> AudioEngineEvent? {
    for _ in 0..<10 {
      guard let event = await iterator.next() else { return nil }
      if case .failed = event { return event }
    }
    return nil
  }

  @Test("a reset with an item loaded replaces the player and reports the item for a reload")
  func resetWithItemLoadedReportsReload() async {
    let (engine, queue, _) = makeSUT()
    var iterator = engine.events.makeAsyncIterator()
    engine.load(track: PlaybackTrack(index: 0, duration: 10), localOffset: 4, rate: 1.0, generation: 3)
    engine.play()
    let observersRemovedBefore = queue.removeObserverCallCount

    queue.simulateMediaServicesReset()

    #expect(queue.replacePlayerCallCount == 1)
    #expect(queue.removeObserverCallCount == observersRemovedBefore + 1)
    #expect(await nextFailure(&iterator) == .failed(generation: 3, .mediaServicesReset))
  }

  @Test("the reload after a reset builds a fresh item on the new player")
  func reloadAfterResetBuildsFreshItem() {
    let (engine, queue, factory) = makeSUT()
    let track = PlaybackTrack(index: 0, duration: 10)
    engine.load(track: track, localOffset: 4, rate: 1.0, generation: 1)
    let itemsMadeBefore = factory.madeItems.count
    let observersAddedBefore = queue.addObserverCallCount

    queue.simulateMediaServicesReset()
    engine.load(track: track, localOffset: 4, rate: 1.0, generation: 2)

    #expect(factory.madeItems.count > itemsMadeBefore)
    #expect(queue.items().first === factory.madeItems[itemsMadeBefore])
    #expect(queue.addObserverCallCount == observersAddedBefore + 1)
  }

  @Test("a reset with nothing loaded replaces the player and reports nothing")
  func resetWithNothingLoadedIsSilent() async {
    let (engine, queue, _) = makeSUT()
    var iterator = engine.events.makeAsyncIterator()

    queue.simulateMediaServicesReset()
    engine.load(track: PlaybackTrack(index: 9, duration: 10), localOffset: 0, rate: 1.0, generation: 1)

    #expect(queue.replacePlayerCallCount == 1)
    // The only failure is the unconfigured track's, proving the reset itself emitted none.
    #expect(
      await nextFailure(&iterator)
        == .failed(
          generation: 1,
          AudioEngineFailure(isRecoverable: false, message: "No stream URL configured for track 9")))
  }
}
