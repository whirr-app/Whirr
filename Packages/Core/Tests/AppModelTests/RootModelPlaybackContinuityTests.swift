import Persistence
import PlayerCore
import TestSupport
import Testing

@testable import AppModel

extension RootModelTests {
  @Test(arguments: [PlayerPhase.playing, .paused, .buffering])
  func rebuildKeepsLiveEpisodeAndOrderedProgress(_ phase: PlayerPhase) async {
    let player = FakePlaybackControlling()
    let sync = FakePlaybackSyncing()
    let original = RootModel(dependencies: makeDependencies(player: player, playbackSync: sync))
    sync.stubStartSession(
      .success(PlaybackModelTests.preparedPlayback(itemID: "rss:7", episodeID: "episode", startPosition: 0)))
    await original.playback.start(itemID: "rss:7", episodeID: "episode")
    player.isPlaybackIntended = phase != .paused
    sync.holdRecordProgressTicks()
    player.pushProgress(
      .init(sequence: 1, itemId: "rss:7", episodeID: "episode", phase: phase, currentTime: 12, listenedDelta: 1))
    await sync.waitForCalls { PlaybackModelTests.tickCalls($0).count >= 1 }
    let intents = player.intents
    let rebuilt = RootModel(
      dependencies: makeDependencies(player: player, playbackSync: sync), continuing: original.playback)
    #expect(rebuilt.playback === original.playback)
    #expect(rebuilt.playback.phase == PlaybackModel.mapPhase(phase))
    #expect(rebuilt.playback.currentTime == 12)
    #expect(rebuilt.playback.isPlaybackIntended(for: "rss:7", episodeID: "episode") == (phase != .paused))
    #expect(player.intents == intents)
    player.pushProgress(
      .init(sequence: 2, itemId: "rss:7", episodeID: "episode", phase: .playing, currentTime: 13, listenedDelta: 1))
    sync.releaseRecordProgressTicks()
    await sync.waitForCalls { PlaybackModelTests.tickCalls($0).count >= 2 }
    #expect(PlaybackModelTests.tickCalls(sync.calls).map(\.currentTime) == [12, 13])
    #expect(rebuilt.playback.currentTime == 13)
    #expect(PlaybackModelTests.startSessionCount(sync.calls) == 1)
  }

  @Test func completionAfterRebuildUsesTheIncomingQueueOnce() async throws {
    let player = FakePlaybackControlling()
    let sync = FakePlaybackSyncing()
    let first = RootModel(dependencies: makeDependencies(player: player, playbackSync: sync))
    sync.stubStartSession(
      .success(PlaybackModelTests.preparedPlayback(itemID: "rss:7", episodeID: "episode", startPosition: 0)))
    await first.playback.start(itemID: "rss:7", episodeID: "episode")
    let queue = RecordingListeningQueue()
    let book = try #require(ListeningIdentity.audiobook(itemID: "book"))
    await queue.configure(rows: [
      ListeningQueueItem(
        id: 1, position: 0, identity: book, primaryTitle: "Book", secondaryTitle: "Author",
        category: .audiobook, isTombstone: false)
    ])
    let next = RootModel(
      dependencies: makeDependencies(player: player, playbackSync: sync, listeningQueueStoring: queue),
      continuing: first.playback)
    sync.stubStartSession(.success(PlaybackModelTests.preparedPlayback(itemID: "book", startPosition: 0)))
    player.pushProgress(
      .init(sequence: 1, itemId: "rss:7", episodeID: "episode", phase: .ended, currentTime: 100, listenedDelta: 1))
    await queue.waitForAcknowledgements(2)
    #expect(next.playback.loadedItemID == "book")
    #expect(await queue.peekCount == 1)
    #expect(PlaybackModelTests.startSessionCount(sync.calls) == 2)
  }

  @Test func rebuildDuringPreparationLoadsExactlyOnce() async {
    let player = FakePlaybackControlling()
    let sync = FakePlaybackSyncing()
    sync.holdStartSession()
    let first = RootModel(dependencies: makeDependencies(player: player, playbackSync: sync))
    let start = Task { await first.playback.start(itemID: "item-1") }
    await sync.waitForCalls { PlaybackModelTests.startSessionCount($0) == 1 }
    let next = RootModel(
      dependencies: makeDependencies(player: player, playbackSync: sync), continuing: first.playback)
    sync.releaseStartSession(with: .success(PlaybackModelTests.preparedPlayback(startPosition: 0)))
    await start.value
    #expect(next.playback.loadedItemID == "item-1")
    #expect(PlaybackModelTests.loadedItems(from: player.intents).count == 1)
  }
}
