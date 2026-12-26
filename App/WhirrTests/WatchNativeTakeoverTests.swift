import AppModel
import Foundation
import PlayerCore
import SyncEngine
import TestSupport
import Testing
import WatchProtocol

@testable import Whirr

/// The phone letting go of a paused feed episode the Watch is playing. The Watch only asks a playing
/// phone to pause, so a report or a listen is all the phone hears.
@MainActor
struct WatchNativeTakeoverTests {
  private let feed = "rss:7"

  @Test("a Watch report naming the paused episode makes the next Play a fresh start")
  func reportTakesOver() async throws {
    let (runtime, harness) = await pausedPhone()
    runtime.noteNativeTakeover(try report("e1"))
    await runtime.takeoverTaskForTesting?.value

    #expect(harness.sync.calls.contains(.stopSession))
    #expect(harness.model.nextPlayStartsFresh(itemID: feed, episodeID: "e1"))
  }

  @Test("a report about another episode, or while the phone plays, changes nothing")
  func otherReportsDoNot() async throws {
    let (runtime, harness) = await pausedPhone()
    runtime.noteNativeTakeover(try report("e2"))
    harness.player.isPlaybackIntended = true
    runtime.noteNativeTakeover(try report("e1"))
    await runtime.takeoverTaskForTesting?.value

    #expect(harness.sync.calls.contains(.stopSession) == false)
    #expect(harness.model.nextPlayStartsFresh(itemID: feed, episodeID: "e1") == false)
  }

  @Test("an arriving Watch listen releases the episode only when the phone has it paused")
  func listenReleasesAPausedEpisode() async {
    let (runtime, harness) = await pausedPhone()
    await runtime.releasePausedEpisode(42, onPhone: .playing(42))
    await runtime.releasePausedEpisode(42, onPhone: .paused(41))
    #expect(harness.sync.calls.contains(.stopSession) == false)

    await runtime.releasePausedEpisode(42, onPhone: .paused(42))
    #expect(harness.sync.calls.contains(.stopSession))
  }

  private func pausedPhone() async -> (WatchCompanionRuntime, PlaybackModelHarness) {
    let harness = PlaybackModelHarness()
    let runtime = WatchCompanionRuntime()
    runtime.bindPodcastsOnly(
      actions: CompanionPlaybackActions(
        playback: harness.model, player: harness.player, canPlayPlayback: true),
      playback: harness.model)
    await harness.startStreaming(
      PlaybackFixture.prepared(
        itemID: feed, episodeID: "e1", startPosition: 20, duration: 200,
        tracks: [
          PlaybackFixture.track(
            index: 0, startOffset: 0, duration: 200, url: URL(string: "https://example.test/e1.mp3")!,
            mimeType: "audio/mpeg", title: "e1")
        ], chapters: []))
    harness.player.isPlaybackIntended = false
    harness.player.pushProgress(
      PlaybackProgressEvent(
        sequence: 1, itemId: feed, episodeID: "e1", phase: .paused, currentTime: 20, listenedDelta: 0))
    await waitUntil("the paused phase") { harness.model.phase == .paused }
    return (runtime, harness)
  }

  private func report(_ episodeID: String) throws -> WatchPlayingReport {
    try WatchPlayingReport(
      accountStamp: .device(installID: "11111111-2222-3333-4444-555555555555"), selection: nil, playing: true,
      observedAt: .now, nativeSelection: WatchNativeSelection(feedID: "7", episodeID: episodeID))
  }
}
