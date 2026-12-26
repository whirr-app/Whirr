import Foundation
import Persistence
import PlayerCore
import TestSupport
import Testing

@testable import AppModel

/// A phone holding a feed episode loaded and paused while the Watch plays on with it.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct RSSPeerTakeoverTests {
  private typealias Fixtures = RSSPlaybackCoordinatorTests

  /// A sleep timer makes the next Play a start and leaves the episode's session open.
  @Test(
    "after the Watch takes over a paused episode, its listen is stored and the next Play starts there",
    arguments: [false, true])
  func thePausedEpisodeStartsWhereTheWatchLeftIt(afterASleepTimer: Bool) async throws {
    let phone = try await PausedPhone(at: 20)
    if afterASleepTimer {
      phone.playback.freshLocalSessionOnNextPlay = (itemID: phone.itemID, episodeID: "episode")
    }
    #expect(phone.tracker.activeEpisodeRowIDs == [phone.episodeID], "a paused episode still counts as this phone's")

    #expect(await phone.handoff.peerTookOver(itemID: phone.itemID, episodeID: "episode"))
    #expect(phone.tracker.activeEpisodeRowIDs.isEmpty)
    #expect(await phone.handoff.peerTookOver(itemID: phone.itemID, episodeID: "episode") == false)
    try await phone.storeWatchListen(at: 90)
    phone.playback.togglePlayPause()

    await waitUntil("the second load") { phone.loads.count == 2 }
    #expect(phone.loads == [20, 90])
  }

  @Test("a skip on the paused phone after the Watch took over is where the next Play starts")
  func aSkipAfterTheTakeoverIsKept() async throws {
    let phone = try await PausedPhone(at: 20)
    #expect(await phone.handoff.peerTookOver(itemID: phone.itemID, episodeID: "episode"))
    try await phone.storeWatchListen(at: 90)

    phone.report(.seeking, at: 50, sequence: 2)
    phone.report(.paused, at: 50, sequence: 3)
    await waitUntil("the skip is stored") {
      (try? await phone.store.fetchState(episodeId: phone.episodeID))?.position == 50
    }
    #expect(phone.tracker.activeEpisodeRowIDs.isEmpty, "the Watch's next listen must not be held back")
    phone.playback.togglePlayPause()

    await waitUntil("the second load") { phone.loads.count == 2 }
    #expect(phone.loads == [20, 50])
  }

  @MainActor
  private struct PausedPhone {
    let itemID: String
    let episodeID: Int64
    let store: RSSEpisodeStateStore
    let tracker = RSSActivePlaybackTracker()
    let player = FakePlaybackControlling()
    let playback: PlaybackModel
    let handoff: CompanionPlaybackHandoff

    init(at position: Double) async throws {
      let fixture = try await Fixtures.makeFixture(episodes: [Fixtures.episode(identityKey: "episode")])
      itemID = fixture.itemID
      episodeID = try #require(fixture.episodeIDs["episode"])
      store = RSSEpisodeStateStore(database: fixture.database)
      _ = try await store.recordTick(
        episodeId: episodeID, position: position, finished: false, capturedSequence: 0, now: Fixtures.date(100))
      playback = PlaybackModel(
        sync: Fixtures.makeCoordinator(fixture: fixture, tracker: tracker), player: player,
        account: FakeAccountLifecycle(), appLifecycle: FakeAppLifecycle())
      handoff = CompanionPlaybackHandoff(
        playback: playback,
        actions: CompanionPlaybackActions(playback: playback, player: player, canPlayPlayback: true))
      await playback.start(itemID: itemID, episodeID: "episode")
      player.isPlaybackIntended = false
      report(.paused, at: position, sequence: 1)
      let model = playback
      await waitUntil("the paused phase") { model.phase == .paused }
    }

    func report(_ phase: PlayerPhase, at position: Double, sequence: Int) {
      player.pushProgress(
        PlaybackProgressEvent(
          sequence: sequence, itemId: itemID, episodeID: "episode", phase: phase, currentTime: position,
          listenedDelta: 0))
    }

    func storeWatchListen(at position: Double) async throws {
      _ = try await RSSPeerListenWriter(store: store).apply(
        episodeId: episodeID, position: position, finished: false, listenedAt: Fixtures.date(1_000),
        duration: 120, now: Fixtures.date(1_001))
    }

    var loads: [Double] {
      player.intents.compactMap {
        if case .load(_, let position, _, _) = $0 { return position } else { return nil }
      }
    }
  }
}
