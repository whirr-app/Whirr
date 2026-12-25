import Foundation
import Persistence
import PlayerCore
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

/// The car's action boundary: every command carries the runtime generation its row was built in,
/// and only an exact, current, account-owned selection reaches the player.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct CarPlayPlaybackActionsTests {

  @Test func playStartsTheExactAudiobook() async throws {
    let harness = Self.makeHarness()
    harness.sync.stubStartSession(.success(Self.preparedPlayback(itemID: "book-1")))
    let identity = try #require(ListeningIdentity.audiobook(itemID: "book-1"))

    let result = await harness.actions.play(identity: identity, generation: 3)

    #expect(result == .accepted)
    #expect(harness.playback.isLoaded(itemID: "book-1", episodeID: nil))
  }

  @Test func playingAQueuedChapterStartsAtTheChapterAndArmsItsEnd() async throws {
    let harness = Self.makeHarness()
    harness.sync.stubStartSession(.success(Self.preparedPlayback(itemID: "book-1")))
    let identity = try #require(ListeningIdentity.audiobook(itemID: "book-1"))

    let result = await harness.actions.play(
      identity: identity,
      chapter: ListeningQueueRowChapter(rowID: 4, chapter: ListeningQueueChapter(start: 20, end: 60, title: "Two")),
      generation: 3)

    #expect(result == .accepted)
    #expect(harness.player.intents.contains(.setSegment(start: 20, end: 60)))
    guard case .load(_, let position, _, _) = harness.player.intents.first else {
      Issue.record("expected a load")
      return
    }
    #expect(position == 20)
  }

  @Test func playStartsTheExactNativeEpisode() async throws {
    let harness = Self.makeHarness()
    let identity = try #require(ListeningIdentity.rssEpisode(feedID: 7, episodeID: "ep-1"))
    harness.sync.stubStartSession(
      .success(Self.preparedPlayback(itemID: identity.itemID, episodeID: "ep-1")))

    let result = await harness.actions.play(identity: identity, generation: 3)

    #expect(result == .accepted)
    #expect(harness.playback.isLoaded(itemID: identity.itemID, episodeID: "ep-1"))
  }

  @Test func rowFromAnEarlierGenerationIsRejectedWithoutStarting() async throws {
    let harness = Self.makeHarness()
    let identity = try #require(ListeningIdentity.audiobook(itemID: "book-1"))

    let result = await harness.actions.play(identity: identity, generation: 2)

    #expect(result == .rejected(.staleGeneration))
    #expect(Self.startCalls(harness.sync).isEmpty)
  }

  @Test func facadeOfAReplacedGraphRejectsEveryAction() async throws {
    let harness = Self.makeHarness()
    await Self.loadPlayback(harness)
    let intents = harness.player.intents
    harness.lease.current = 4
    let identity = try #require(ListeningIdentity.audiobook(itemID: "book-2"))
    let chapter = try #require(harness.player.state.item?.chapters.chapters.first)

    #expect(await harness.actions.play(identity: identity, generation: 3) == .rejected(.staleGeneration))
    #expect(await harness.actions.resumeLastPlayed() == .rejected(.staleGeneration))
    #expect(
      harness.actions.selectChapter(chapter, itemID: "item-1", episodeID: nil, generation: 3)
        == .rejected(.staleGeneration))
    #expect(harness.actions.setRate(1.5, generation: 3) == .rejected(.staleGeneration))
    #expect(harness.player.intents == intents)
  }

  @Test func graphReplacedDuringPreparationIsNotAccepted() async throws {
    let harness = Self.makeHarness()
    harness.sync.stubStartSession(.success(Self.preparedPlayback(itemID: "book-1")))
    let identity = try #require(ListeningIdentity.audiobook(itemID: "book-1"))
    harness.playback.authorizePlaybackStart = { _, _ in
      harness.lease.current = 4
      return .allowed(position: nil)
    }

    let result = await harness.actions.play(identity: identity, generation: 3)

    #expect(result == .rejected(.staleGeneration))
  }

  @Test func graphThatCannotPlayIsRejected() async throws {
    let harness = Self.makeHarness(canPlayPlayback: false)
    let identity = try #require(ListeningIdentity.audiobook(itemID: "book-1"))

    #expect(await harness.actions.play(identity: identity, generation: 3) == .rejected(.accountUnavailable))
    #expect(await harness.actions.resumeLastPlayed() == .rejected(.accountUnavailable))
    #expect(Self.startCalls(harness.sync).isEmpty)
  }

  @Test func graphThatCanPlayStartsWithoutAnAccount() async throws {
    let harness = Self.makeHarness(canPlayPlayback: true)
    harness.account.isAuthenticated = false
    harness.sync.stubStartSession(.success(Self.preparedPlayback(itemID: "book-1")))
    let identity = try #require(ListeningIdentity.audiobook(itemID: "book-1"))

    #expect(await harness.actions.play(identity: identity, generation: 3) == .accepted)
    #expect(harness.playback.isLoaded(itemID: "book-1", episodeID: nil))
  }

  @Test func quiescedGraphIsRejected() async throws {
    let harness = Self.makeHarness()
    await harness.playback.prepareForLogout()
    let identity = try #require(ListeningIdentity.audiobook(itemID: "book-1"))

    #expect(await harness.actions.play(identity: identity, generation: 3) == .rejected(.accountUnavailable))
    #expect(Self.startCalls(harness.sync).isEmpty)
  }

  @Test func failedPreparationIsReportedAndNothingElseIsStarted() async throws {
    let harness = Self.makeHarness()
    harness.sync.stubStartSession(.failure(PlaybackCoordinatorError.unknownItem("book-1")))
    let identity = try #require(ListeningIdentity.audiobook(itemID: "book-1"))

    let result = await harness.actions.play(identity: identity, generation: 3)

    #expect(result == .rejected(.preparationFailed))
    #expect(Self.startCalls(harness.sync).count == 1)
    #expect(harness.player.intents.contains(.play) == false)
  }

  @Test func resumeStartsTheBookmarkWithoutWaitingForObservation() async {
    let harness = Self.makeHarness()
    harness.bookmarks.stubFetchBookmark(
      PlaybackBookmark(
        serverItemId: "item-1", title: "Title", author: "Author", durationSeconds: 100,
        positionSeconds: 10, isFinished: false))
    harness.sync.stubStartSession(.success(Self.preparedPlayback(itemID: "item-1")))

    #expect(await harness.actions.resumeLastPlayed() == .accepted)
    #expect(harness.playback.isLoaded(itemID: "item-1", episodeID: nil))
  }

  @Test func resumeWithNothingToResumeSaysSo() async {
    let harness = Self.makeHarness()

    #expect(await harness.actions.resumeLastPlayed() == .rejected(.nothingToResume))
    #expect(Self.startCalls(harness.sync).isEmpty)
  }

  @Test func resumeBookNamesTheBookmarkWithoutStartingIt() async {
    let harness = Self.makeHarness()
    harness.bookmarks.stubFetchBookmark(
      PlaybackBookmark(
        serverItemId: "item-1", title: "Title", author: "Author", durationSeconds: 100,
        positionSeconds: 10, isFinished: false))

    #expect(await harness.actions.resumeBookID() == "item-1")
    #expect(Self.startCalls(harness.sync).isEmpty)
  }

  @Test func resumeBookIsTheLoadedBookAndNilForAReplacedGraph() async {
    let harness = Self.makeHarness()
    await Self.loadPlayback(harness)

    #expect(await harness.actions.resumeBookID() == "item-1")
    harness.lease.current = 4
    #expect(await harness.actions.resumeBookID() == nil)
  }

  @Test func leasedPickUpAudioRefusesOnceTheGraphIsReplaced() async {
    let harness = Self.makeHarness()
    let inner = FakePickUpAudio(source: nil)
    let audio = harness.actions.leased(inner)

    audio.play(itemID: "item-1", from: 30)
    #expect(inner.plays.map(\.time) == [30])
    harness.lease.current = 4
    audio.play(itemID: "item-1", from: 40)
    #expect(await audio.loadedSource(itemID: "item-1") == nil)
    #expect(inner.plays.map(\.time) == [30])
    #expect(inner.loadRequests.isEmpty)
  }

  @Test func selectingAChapterOfTheLoadedItemSendsThatChapter() async throws {
    let harness = Self.makeHarness()
    await Self.loadPlayback(harness)
    let chapter = try #require(harness.player.state.item?.chapters.chapters.last)

    let result = harness.actions.selectChapter(chapter, itemID: "item-1", episodeID: nil, generation: 3)

    #expect(result == .accepted)
    #expect(harness.player.intents.last == .selectChapter(chapter))
  }

  @Test func chapterRowOfAnotherItemIsRejected() async throws {
    let harness = Self.makeHarness()
    await Self.loadPlayback(harness)
    let intents = harness.player.intents
    let chapter = try #require(harness.player.state.item?.chapters.chapters.first)

    #expect(
      harness.actions.selectChapter(chapter, itemID: "other", episodeID: nil, generation: 3)
        == .rejected(.noActivePlayback))
    #expect(
      harness.actions.selectChapter(
        PlaybackChapter(id: "9", title: "Elsewhere", start: 400, end: 500),
        itemID: "item-1", episodeID: nil, generation: 3) == .rejected(.invalidChapter))
    #expect(harness.player.intents == intents)
  }

  @Test func rateIsValidatedAndAppliedToTheLoadedItem() async {
    let harness = Self.makeHarness()
    #expect(harness.actions.setRate(1.5, generation: 3) == .rejected(.noActivePlayback))
    await Self.loadPlayback(harness)

    #expect(harness.actions.setRate(.nan, generation: 3) == .rejected(.invalidRate))
    #expect(harness.actions.setRate(1.5, generation: 3) == .accepted)
    #expect(harness.player.intents.last == .setRate(1.5))
  }

  @MainActor
  // MARK: - Smart lists

  /// A list of one followed feed with a newer and an older episode, and a starter that loads
  /// whatever it is asked to start, as the phone's adapter does.
  private static func makeListHarness() async throws -> (Harness, SmartListFixture, SmartList, SmartListPlaybackSpy) {
    let fixture = try SmartListFixture()
    let feed = try await fixture.feed("https://a.example/feed", title: "Show A")
    try await fixture.episode(feed: feed, "new", ageSeconds: 60)
    try await fixture.episode(feed: feed, "old", ageSeconds: 3_600)
    let list = try await fixture.services.store.create(name: "Commute")
    let spy = SmartListPlaybackSpy()
    let harness = makeHarness(smartLists: fixture.services, listStarter: spy)
    spy.onStart = { [weak spy] in
      guard let call = spy?.calls.last else { return }
      harness.sync.stubStartSession(
        .success(preparedPlayback(itemID: call.itemID, episodeID: call.episodeID)))
      await harness.playback.start(itemID: call.itemID, episodeID: call.episodeID)
    }
    return (harness, fixture, list, spy)
  }

  @Test func listPlayStartsTheFirstUnfinishedEpisodeThroughTheListStarter() async throws {
    let (harness, fixture, list, spy) = try await Self.makeListHarness()
    let newest = try #require(
      try await fixture.services.makeReading(true).topEpisodes(listID: list.id, count: 1).first)
    #expect(newest.episode.title == "T-new")

    let result = await harness.actions.playList(listID: list.id, generation: 3)

    let started = try #require(
      ListeningIdentity.resolving(itemID: newest.itemID, episodeID: newest.episodeID))
    #expect(result == .acceptedEpisode(started))
    #expect(spy.calls == [.init(listID: list.id, itemID: newest.itemID, episodeID: newest.episodeID)])
  }

  @Test func listWithNothingLeftToPlaySaysSoAndStartsNothing() async throws {
    let fixture = try SmartListFixture()
    let feed = try await fixture.feed("https://a.example/feed")
    try await fixture.finish(try await fixture.episode(feed: feed, "heard"))
    let list = try await fixture.services.store.create(
      name: "Heard", rules: SmartListRules(includePlayed: true))
    let spy = SmartListPlaybackSpy()
    let harness = Self.makeHarness(smartLists: fixture.services, listStarter: spy)
    #expect(try await fixture.services.makeReading(true).fetchSnapshot(listID: list.id).episodes.count == 1)

    #expect(await harness.actions.playList(listID: list.id, generation: 3) == .rejected(.nothingToPlay))
    #expect(spy.calls.isEmpty)
    #expect(CarPlayFeedback(.nothingToPlay).alert?.canRetry == false)
  }

  @Test func listEpisodeStartsThatEpisodeThroughTheListStarter() async throws {
    let (harness, fixture, list, spy) = try await Self.makeListHarness()
    let rows = try await fixture.services.makeReading(true).topEpisodes(listID: list.id, count: 2)
    let older = try #require(rows.last)
    let identity = try #require(
      ListeningIdentity.resolving(itemID: older.itemID, episodeID: older.episodeID))

    #expect(await harness.actions.playFromList(listID: list.id, identity: identity, generation: 3) == .accepted)
    #expect(spy.calls == [.init(listID: list.id, itemID: older.itemID, episodeID: older.episodeID)])
  }

  @Test func deletedListIsNoLongerAvailable() async throws {
    let (harness, fixture, list, spy) = try await Self.makeListHarness()
    let identity = try #require(ListeningIdentity.podcastEpisode(itemID: "show", episodeID: "a"))
    try await fixture.services.store.delete(id: list.id)

    #expect(await harness.actions.playList(listID: list.id, generation: 3) == .rejected(.invalidSelection))
    #expect(
      await harness.actions.playFromList(listID: list.id, identity: identity, generation: 3)
        == .rejected(.invalidSelection))
    #expect(spy.calls.isEmpty)
  }

  @Test func staleListRowsAreRefusedBeforeAnyRead() async throws {
    let (harness, _, list, spy) = try await Self.makeListHarness()
    let identity = try #require(ListeningIdentity.podcastEpisode(itemID: "show", episodeID: "a"))

    #expect(await harness.actions.playList(listID: list.id, generation: 2) == .rejected(.staleGeneration))
    #expect(
      await harness.actions.playFromList(listID: list.id, identity: identity, generation: 2)
        == .rejected(.staleGeneration))
    harness.lease.current = 4
    #expect(await harness.actions.playList(listID: list.id, generation: 3) == .rejected(.staleGeneration))
    #expect(spy.calls.isEmpty)
  }

  @Test func graphWithoutSmartListsRefusesListSelections() async throws {
    let harness = Self.makeHarness()
    let identity = try #require(ListeningIdentity.podcastEpisode(itemID: "show", episodeID: "a"))

    #expect(await harness.actions.playList(listID: 1, generation: 3) == .rejected(.invalidSelection))
    #expect(
      await harness.actions.playFromList(listID: 1, identity: identity, generation: 3)
        == .rejected(.invalidSelection))
  }

  private final class Lease {
    var current = 3
  }

  private struct Harness {
    let actions: CarPlayPlaybackActions
    let playback: PlaybackModel
    let player: FakePlaybackControlling
    let sync: FakePlaybackSyncing
    let bookmarks: FakePlaybackBookmarkStoring
    let account: FakeAccountLifecycle
    let lease: Lease
  }

  private static func makeHarness(
    canPlayPlayback: Bool = true, smartLists: SmartListServices? = nil,
    listStarter: SmartListPlaybackSpy? = nil
  ) -> Harness {
    let account = FakeAccountLifecycle()
    account.isAuthenticated = canPlayPlayback
    let bookmarks = FakePlaybackBookmarkStoring()
    let playback = PlaybackModelHarness(account: account, bookmarkStore: bookmarks)
    let lease = Lease()
    let actions = CarPlayPlaybackActions(
      generation: 3, currentGeneration: { lease.current },
      playback: playback.model, player: playback.player,
      canPlayPlayback: canPlayPlayback,
      bookmarkStore: bookmarks, smartLists: smartLists, listStarter: listStarter)
    return Harness(
      actions: actions, playback: playback.model, player: playback.player, sync: playback.sync,
      bookmarks: bookmarks, account: account, lease: lease)
  }

  private static func loadPlayback(_ harness: Harness) async {
    harness.sync.stubStartSession(
      .success(
        preparedPlayback(
          itemID: "item-1",
          chapters: [
            PreparedPlaybackChapter(id: 1, start: 0, end: 50, title: "One"),
            PreparedPlaybackChapter(id: 2, start: 50, end: 100, title: "Two"),
          ])))
    await harness.playback.start(itemID: "item-1")
    if case .load(let item, let initialGlobalPosition, let rate, _) = harness.player.intents.first {
      harness.player.state = PlayerState(
        phase: .playing, item: item, currentTrackIndex: 0,
        globalPosition: initialGlobalPosition, rate: rate, isPlaybackIntended: true)
    }
  }

  private static func preparedPlayback(
    itemID: String, episodeID: String? = nil, chapters: [PreparedPlaybackChapter] = []
  ) -> PreparedPlayback {
    PlaybackFixture.prepared(
      itemID: itemID, episodeID: episodeID, startPosition: 0, duration: 100,
      tracks: [
        PlaybackFixture.track(
          index: 0, startOffset: 0, duration: 100,
          url: URL(string: "https://example.test/track.mp3")!, mimeType: "audio/mpeg",
          title: "Track")
      ], chapters: chapters)
  }

  private static func startCalls(_ sync: FakePlaybackSyncing) -> [FakePlaybackSyncing.RecordedCall] {
    sync.calls.filter {
      if case .startSession = $0 { return true }
      return false
    }
  }
}
