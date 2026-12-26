import Foundation
import PlayerCore
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

/// A finished title played again, through the real player: what the player says while it loads must
/// not finish the title a second time.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ReplayAfterFinishTests {
  @Test func aFinishedEpisodePlayedAgainKeepsPlaying() async {
    let engine = EndingEngine()
    let player = PlayerController(engine: engine, clock: SystemPlaybackClock())
    let sync = FakePlaybackSyncing()
    let model = PlaybackModel(
      sync: sync, player: player, account: FakeAccountLifecycle(), appLifecycle: FakeAppLifecycle(),
      bookmarkStore: FakePlaybackBookmarkStoring())
    sync.stubStartSession(
      .success(
        PreparedPlayback(
          itemID: "show", episodeID: "one", startPosition: 0, duration: 100,
          tracks: [
            PreparedPlaybackTrack(
              index: 0, startOffset: 0, duration: 100, url: URL(string: "https://example.test/one.mp3")!,
              mimeType: "audio/mpeg", title: "One")
          ],
          chapters: [], source: .streaming)))

    await model.start(itemID: "show", episodeID: "one")
    engine.send { .ready(generation: $0) }
    await waitUntil { model.phase == .playing }
    engine.send { .trackFinished(generation: $0) }
    await waitUntil { model.activeItemID == nil }

    await model.start(itemID: "show", episodeID: "one", fromStart: true)
    engine.send { .ready(generation: $0) }
    // Reports reach the sync side in order, so the second `.playing` comes after all of the load's.
    await waitUntil {
      sync.notifyPlaybackPhaseCalls.filter { $0 == .playing }.count == 2 || model.activeItemID == nil
    }

    #expect(model.activeItemID == "show")
    #expect(sync.progressTicks.filter(\.isFinished).count == 1)
    await model.stop()
  }
}

@MainActor
private final class EndingEngine: AudioEngine {
  let events: AsyncStream<AudioEngineEvent>
  private let continuation: AsyncStream<AudioEngineEvent>.Continuation
  private var generation = 0

  init() { (events, continuation) = AsyncStream.makeStream() }

  func send(_ event: (Int) -> AudioEngineEvent) { continuation.yield(event(generation)) }

  func load(track: PlaybackTrack, localOffset: Double, rate: Double, generation: Int, trim: PlayerTrimMap?) {
    self.generation = generation
  }
  func play() {}
  func pause() {}
  func seek(toLocalOffset offset: Double) {}
  func setRate(_ rate: Double) {}
  func setVolume(_ volume: Double) {}
  func setBoundary(atLocalOffset offset: Double?) {}
  func stop() {}
}
