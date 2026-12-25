import AVFoundation
import PlayerCore
import Testing

@testable import Whirr

/// `AVPlayerItemNewErrorLogEntry` on the current item. A streamed item whose stamped Bearer
/// expires mid-play can be refused without AVFoundation failing it, so the player only waits; the
/// adapter turns a `401` entry into the authentication failure `PlayerController` renews for.
@MainActor
@Suite("AVQueuePlayerAudioEngine error log", .timeLimit(.minutes(1)))
struct AVAudioEngineErrorLogTests {

  private let streamURL = URL(string: "https://example.com/api/items/1/file/2")!

  private func makeLoadedSUT() -> (engine: AVQueuePlayerAudioEngine, factory: FakeItemFactory) {
    let factory = FakeItemFactory()
    let engine = AVQueuePlayerAudioEngine(
      queuePlayer: FakeQueuePlayer(), itemFactory: factory,
      session: AudioSessionConfigurator(session: FakeAudioSessionControlling()))
    engine.configure(tracks: [PlaybackTrackResource(trackIndex: 0, url: streamURL)])
    engine.load(track: PlaybackTrack(index: 0, duration: 10), localOffset: 0, rate: 1.0, generation: 1)
    return (engine, factory)
  }

  @Test("a 401 entry fails the item as an authentication failure")
  func unauthorizedEntryFailsTheItem() async {
    let (engine, factory) = makeLoadedSUT()
    var iterator = engine.events.makeAsyncIterator()

    factory.madeItems[0].simulateErrorLogEntry(statusCode: 401)

    guard case .failed(let generation, let failure) = await iterator.next() else {
      Issue.record("expected a failure event")
      return
    }
    #expect(generation == 1)
    #expect(failure.isAuthenticationFailure)
    #expect(failure.isRecoverable)
    #expect(factory.madeItems[0].isUnusable)
  }

  @Test("a refused item is not reused by the reload that follows")
  func refusedItemIsReplacedOnReload() {
    let (engine, factory) = makeLoadedSUT()
    factory.madeItems[0].simulateErrorLogEntry(statusCode: 401)

    engine.load(track: PlaybackTrack(index: 0, duration: 10), localOffset: 0, rate: 1.0, generation: 2)

    #expect(factory.madeItems.count == 2)
  }

  @Test("repeated 401 entries fail the item once")
  func repeatedUnauthorizedEntriesFailOnce() async {
    let (engine, factory) = makeLoadedSUT()
    var iterator = engine.events.makeAsyncIterator()
    let item = factory.madeItems[0]

    item.simulateErrorLogEntry(statusCode: 401)
    item.simulateErrorLogEntry(statusCode: 401)
    item.simulateReady()

    guard case .failed = await iterator.next() else {
      Issue.record("expected a failure event")
      return
    }
    #expect(await iterator.next() == .ready(generation: 1))
  }

  @Test("an entry with any other status emits nothing")
  func otherStatusEmitsNothing() async {
    let (engine, factory) = makeLoadedSUT()
    var iterator = engine.events.makeAsyncIterator()
    let item = factory.madeItems[0]

    item.simulateErrorLogEntry(statusCode: 503)
    item.simulateErrorLogEntry(statusCode: 0)
    item.simulateReady()

    #expect(await iterator.next() == .ready(generation: 1))
    #expect(item.isUnusable == false)
  }

  @Test("a displaced item's 401 entry emits nothing")
  func displacedItemEntryEmitsNothing() async {
    let (engine, factory) = makeLoadedSUT()
    let staleItem = factory.madeItems[0]
    engine.configure(tracks: [
      PlaybackTrackResource(trackIndex: 5, url: URL(string: "https://example.com/api/items/1/file/3")!)
    ])
    engine.load(track: PlaybackTrack(index: 5, duration: 10), localOffset: 0, rate: 1.0, generation: 2)
    var iterator = engine.events.makeAsyncIterator()

    staleItem.simulateErrorLogEntry(statusCode: 401)
    factory.madeItems[1].simulateReady()

    #expect(await iterator.next() == .ready(generation: 2))
  }
}
