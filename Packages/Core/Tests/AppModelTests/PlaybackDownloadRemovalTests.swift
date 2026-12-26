import Foundation
import Persistence
import PlayerCore
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

/// Removing a download by hand while its title is loaded.
@MainActor
@Suite("Playback and a hand removal", .timeLimit(.minutes(1)))
struct PlaybackDownloadRemovalTests {

  @Test(arguments: [true, false])
  func aLocalTitlePlayingOrPausedCloses(playing: Bool) async {
    let harness = PlaybackModelHarness()
    await harness.startStreaming(Self.prepared("book", .local))
    harness.player.isPlaybackIntended = playing

    await harness.model.stopForDownloadRemoval(.item("book"))

    #expect(harness.model.loadedItemID == nil)
    #expect(harness.model.activeItemID == nil)
    #expect(harness.model.phase == .idle)
    #expect(harness.player.intents.last == .stop)
    #expect(harness.sync.calls.contains(.stopSession))
    let starts = harness.sync.calls.filter { if case .startSession = $0 { true } else { false } }
    #expect(starts.count == 1, "nothing else starts")
  }

  @Test func theCloseIsCompleteBeforeTheRemovalGoesOn() async {
    let harness = PlaybackModelHarness()
    await harness.startStreaming(Self.prepared("book", .local))
    harness.sync.holdStopSession()
    let removed = Locked(false)

    let removal = Task {
      await harness.model.stopForDownloadRemoval(.item("book"))
      removed.value = true
    }
    await waitUntil { harness.sync.calls.contains(.stopSession) }
    #expect(removed.value == false)
    harness.sync.releaseStopSession()
    await removal.value
    #expect(removed.value)
  }

  @Test func aNativeEpisodesPlaceIsSaved() async throws {
    let harness = PlaybackModelHarness()
    let show = try #require(PodcastSourceIdentity.rss(feedId: 7)?.itemId)
    await harness.startStreaming(Self.prepared(show, episodeID: "e1", .local))
    harness.player.state.globalPosition = 42

    await harness.model.stopForDownloadRemoval(.episode(itemID: show, episodeID: "e1"))

    let saved = harness.sync.calls.contains {
      if case .recordProgressTick(let item, 42, _, false, _) = $0 { return item == show }
      return false
    }
    #expect(saved)
  }

  @Test func aStreamingOrUnrelatedTitlePlaysOn() async {
    let streaming = PlaybackModelHarness()
    await streaming.startStreaming(Self.prepared("book", .streaming))
    await streaming.model.stopForDownloadRemoval(.everything)
    #expect(streaming.model.loadedItemID == "book")
    #expect(streaming.sync.calls.contains(.stopSession) == false)

    let sibling = PlaybackModelHarness()
    await sibling.startStreaming(Self.prepared("show", episodeID: "e1", .local))
    await sibling.model.stopForDownloadRemoval(.episode(itemID: "show", episodeID: "e2"))
    #expect(sibling.model.loadedEpisodeID == "e1")
    #expect(sibling.sync.calls.contains(.stopSession) == false)
  }

  @Test func nothingLoadedSendsNoClose() async {
    let harness = PlaybackModelHarness()
    await harness.model.stopForDownloadRemoval(.everything)
    #expect(harness.player.intents.isEmpty)
    #expect(harness.sync.calls.contains(.stopSession) == false)
  }

  /// The swap to the local copy is under way, so the title is about to play from the files.
  @Test func aTitleBeingMovedToItsLocalCopyCloses() async {
    let downloads = FakeDownloadReading()
    let harness = PlaybackModelHarness(downloadReading: downloads)
    await harness.startStreaming(Self.prepared("book", .streaming))
    harness.player.isPlaybackIntended = true
    harness.player.pushProgress(
      PlaybackProgressEvent(
        sequence: 1, itemId: "book", episodeID: nil, phase: .playing, currentTime: 10, listenedDelta: 0))
    await waitUntil { harness.model.phase == .playing }
    harness.sync.stubPromoteStreamingSessionToLocalDownload(Self.prepared("book", .local))
    harness.sync.holdPromotion()
    downloads.pushStatus(.completed, itemId: "book")
    await waitUntil { harness.sync.parkedPromotionCount == 1 }

    let removal = Task { await harness.model.stopForDownloadRemoval(.item("book")) }
    _ = await awaitQuiescence("close calls", stableFor: 10, recordingIssue: false) {
      String(harness.sync.calls.contains(.stopSession))
    }
    #expect(harness.model.loadedItemID == "book")
    harness.sync.releasePromotion()
    await removal.value

    #expect(harness.model.loadedItemID == nil)
    #expect(harness.sync.calls.contains(.stopSession))
  }

  @Test func anEpisodeBeingMovedToItsLocalCopyCloses() async throws {
    let show = try #require(PodcastSourceIdentity.rss(feedId: 7)?.itemId)
    let downloads = FakeDownloadReading()
    let harness = PlaybackModelHarness(downloadReading: downloads)
    await harness.startStreaming(Self.prepared(show, episodeID: "e1", .streaming))
    harness.player.isPlaybackIntended = true
    harness.player.pushProgress(
      PlaybackProgressEvent(
        sequence: 1, itemId: show, episodeID: "e1", phase: .playing, currentTime: 10, listenedDelta: 0))
    await waitUntil { harness.model.phase == .playing }
    harness.sync.stubPromoteStreamingSessionToLocalDownload(Self.prepared(show, episodeID: "e1", .local))
    harness.sync.holdPromotion()
    downloads.pushEpisodePresence([EpisodeDownloadKey(itemID: show, episodeID: "e1"): .completed])
    await waitUntil { harness.sync.parkedPromotionCount == 1 }

    let removal = Task {
      await harness.model.stopForDownloadRemoval(.episode(itemID: show, episodeID: "e1"))
    }
    _ = await awaitQuiescence("close calls", stableFor: 10, recordingIssue: false) {
      String(harness.sync.calls.contains(.stopSession))
    }
    #expect(harness.model.loadedItemID == show)
    harness.sync.releasePromotion()
    await removal.value

    #expect(harness.model.loadedItemID == nil)
    #expect(harness.sync.calls.contains(.stopSession))
  }

  /// The same title reaching its end does start the next, which shows that the queue is connected.
  @Test func aRemovalDoesNotStartUpNext() async throws {
    let show = try #require(PodcastSourceIdentity.rss(feedId: 7)?.itemId)
    let next = ListeningQueueItem(
      id: 1, position: 0, identity: try #require(ListeningIdentity.audiobook(itemID: "next")),
      primaryTitle: "Next", secondaryTitle: "", category: .audiobook, isTombstone: false)
    for ends in [false, true] {
      let queue = FakeListeningQueueStoring(rows: [next])
      let harness = PlaybackModelHarness(listeningQueue: queue)
      await harness.startStreaming(Self.prepared(show, episodeID: "e1", .local))
      if ends {
        harness.stubPrepared(Self.prepared("next", .local))
        harness.player.pushProgress(
          PlaybackProgressEvent(
            sequence: 1, itemId: show, episodeID: "e1", phase: .ended, currentTime: 100, listenedDelta: 0,
            endBehavior: .advanceQueue))
        await waitUntil { harness.model.loadedItemID == "next" }
        continue
      }
      await harness.model.stopForDownloadRemoval(.episode(itemID: show, episodeID: "e1"))
      _ = await awaitQuiescence("queue", stableFor: 10, recordingIssue: false) { "\(queue.calls.count)" }
      #expect(queue.calls.contains(.peekNextLive) == false)
      #expect(harness.model.activeItemID == nil)
    }
  }

  /// The replacement retires the old title itself, so the removal must not stop what replaced it.
  @Test func aTitleBeingReplacedIsLeftToItsReplacement() async {
    let harness = PlaybackModelHarness()
    await harness.startStreaming(Self.prepared("old", .local))
    harness.sync.holdStartSession()
    let start = Task { await harness.model.start(itemID: "new") }
    await waitUntil { harness.sync.parkedStartSessionCount == 1 }

    let finished = Locked(false)
    let removal = Task {
      await harness.model.stopForDownloadRemoval(.item("old"))
      finished.value = true
    }
    _ = await awaitQuiescence("removal", stableFor: 10, recordingIssue: false) { "\(finished.value)" }
    #expect(finished.value == false, "the old title is still loaded, so the removal waits")
    harness.sync.releaseStartSession(with: .success(Self.prepared("new", .local)))
    await start.value
    await removal.value

    #expect(harness.model.loadedItemID == "new")
    #expect(harness.sync.calls.contains(.stopSession) == false)
  }

  private static func prepared(
    _ itemID: String, episodeID: String? = nil, _ source: PreparedPlaybackSource
  ) -> PreparedPlayback {
    PlaybackFixture.prepared(itemID: itemID, episodeID: episodeID, source: source)
  }
}
