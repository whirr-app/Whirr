import Foundation
import Persistence
import PlayerCore
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

/// "Start Up Next when this chapter ends": a one-shot that stops
/// the playing audiobook at the end of its chapter, starts the first Up Next row, and returns the
/// book to the front of Up Next.
@Suite(.timeLimit(.minutes(1)))
struct UpNextAfterChapterPlaybackTests {
  private static let chapterTwo = ListeningQueueChapter(start: 1_000, end: 2_000, title: "Two")
  private static let chapterThree = ListeningQueueChapter(start: 2_000, end: 2_500, title: "Three")

  // MARK: - Choosing it

  @MainActor
  @Test("choosing it for a playing audiobook asks for the chapter stop")
  func choosingItAsksForTheChapterStop() async throws {
    let (world, reading) = Self.makeWorld()
    try await Self.playBook(world)
    await Self.queue([Self.row(1, Self.episode("a"))], in: world, reading)
    let before = world.player.intents.count

    world.model.setUpNextAfterChapter(true)

    #expect(world.model.upNextAfterChapter)
    #expect(Self.chapterStops(world.player.intents.dropFirst(before)) == [true])

    world.model.setUpNextAfterChapter(false)

    #expect(world.model.upNextAfterChapter == false)
    #expect(Self.chapterStops(world.player.intents.dropFirst(before)) == [true, false])
  }

  @MainActor
  @Test("turning it on with an empty Up Next is refused: there is nothing to start")
  func emptyUpNextRefusesIt() async throws {
    let (world, _) = Self.makeWorld()
    try await Self.playBook(world)

    world.model.setUpNextAfterChapter(true)

    #expect(world.model.upNextAfterChapter == false)
    #expect(Self.chapterStops(world.player.intents).isEmpty)
  }

  @MainActor
  @Test("an episode, or nothing loaded, ignores it")
  func episodeIgnoresIt() async throws {
    let (world, reading) = Self.makeWorld()
    await Self.queue([Self.row(1, Self.episode("b"))], in: world, reading)
    world.model.setUpNextAfterChapter(true)
    #expect(world.model.upNextAfterChapter == false)

    world.sync.stubStartSession(.success(Self.prepared("show", "a")))
    await world.model.start(itemID: "show", episodeID: "a")
    world.model.setUpNextAfterChapter(true)

    #expect(world.model.upNextAfterChapter == false)
    #expect(Self.chapterStops(world.player.intents).isEmpty)
  }

  @MainActor
  @Test("before the first play, the shown audiobook takes it, and its load arms the stop")
  func shownBookTakesItBeforeFirstPlay() async throws {
    let (world, reading) = Self.makeWorld()
    await Self.queue([Self.row(1, Self.episode("a"))], in: world, reading)
    Self.show("book-1", in: world)

    #expect(world.model.chapterHandOffItemID == "book-1")
    world.model.setUpNextAfterChapter(true)
    #expect(world.model.upNextAfterChapter)
    #expect(Self.chapterStops(world.player.intents).isEmpty)

    try await Self.playBook(world)

    #expect(world.model.upNextAfterChapter)
    #expect(Self.chapterStops(world.player.intents) == [true])
  }

  @MainActor
  @Test("before the first play, starting another title drops it")
  func anotherTitleBeforeFirstPlayDropsIt() async throws {
    let (world, reading) = Self.makeWorld()
    await Self.queue([Self.row(1, Self.episode("a"))], in: world, reading)
    Self.show("book-1", in: world)
    world.model.setUpNextAfterChapter(true)

    world.sync.stubStartSession(.success(Self.prepared("book-2")))
    await world.model.start(itemID: "book-2")

    #expect(world.model.upNextAfterChapter == false)
    #expect(Self.chapterStops(world.player.intents).allSatisfy { $0 == false })
  }

  @MainActor
  @Test("a shown episode or finished book takes no choice")
  func shownEpisodeOrFinishedBookTakesNone() async throws {
    let (world, reading) = Self.makeWorld()
    await Self.queue([Self.row(1, Self.episode("a"))], in: world, reading)
    Self.show("show", episodeID: "b", in: world)
    #expect(world.model.chapterHandOffItemID == nil)

    Self.show("book-1", isFinished: true, in: world)
    #expect(world.model.chapterHandOffItemID == nil)
    world.model.setUpNextAfterChapter(true)
    #expect(world.model.upNextAfterChapter == false)
  }

  // MARK: - The hand-off

  @MainActor
  @Test("the chapter's end starts the first row and returns the book to the front")
  func chapterEndHandsOffAndReturnsTheBook() async throws {
    let (world, reading) = Self.makeWorld()
    let book = try #require(ListeningIdentity.audiobook(itemID: "book-1"))
    let episode = Self.episode("a")
    try await Self.playBook(world)
    await Self.queue([Self.row(1, episode)], in: world, reading)
    world.model.setUpNextAfterChapter(true)

    world.sync.stubStartSession(.success(Self.prepared("show", "a")))
    world.player.pushProgress(Self.progress(at: 2_000, segmentEnd: .reached))
    await world.queue.waitForAcknowledgements(2)

    #expect(world.model.loadedEpisodeID == "a")
    #expect(await world.queue.returned == [book])
    #expect(await world.queue.identities == [book])
    #expect(world.model.upNextAfterChapter == false, "a one-shot")
  }

  @MainActor
  @Test("a chapter row of the same book next plays on in place and returns nothing")
  func sameBookChapterNextPlaysInPlace() async throws {
    let (world, reading) = Self.makeWorld()
    let book = try #require(ListeningIdentity.audiobook(itemID: "book-1"))
    try await Self.playBook(world)
    await Self.queue([Self.row(1, book, chapter: Self.chapterThree)], in: world, reading)
    world.model.setUpNextAfterChapter(true)

    world.player.pushProgress(Self.progress(at: 2_000, segmentEnd: .reached))
    await world.queue.waitForAcknowledgements(2)

    #expect(world.model.loadedItemID == "book-1")
    #expect(await world.queue.returned.isEmpty)
    #expect(world.player.intents.suffix(2) == [.setSegment(start: 2_000, end: 2_500), .play])
    #expect(world.model.upNextAfterChapter == false)
  }

  @MainActor
  @Test("without the choice, a stop at a queued chapter's end returns nothing")
  func queuedChapterEndReturnsNothing() async throws {
    let (world, _) = Self.makeWorld()
    let book = try #require(ListeningIdentity.audiobook(itemID: "book-1"))
    world.sync.stubStartSession(.success(Self.prepared("book-1")))
    await world.model.start(identity: book, queuedChapter: Self.queued(Self.chapterTwo))
    await world.queue.configure(rows: [Self.row(1, Self.episode("a"))])

    world.sync.stubStartSession(.success(Self.prepared("show", "a")))
    world.player.pushProgress(Self.progress(at: 2_000, segmentEnd: .reached))
    await world.queue.waitForAcknowledgements(2)

    #expect(world.model.loadedEpisodeID == "a")
    #expect(await world.queue.returned.isEmpty)
  }

  /// The chapter's end can wait behind a slow server while the finished download takes over.
  @MainActor
  @Test("the chapter's end still hands off when the files take over before it is handled")
  func chapterEndHandsOffAcrossASwitchToTheFiles() async throws {
    let downloads = FakeDownloadReading()
    let (world, reading) = Self.makeWorld(downloads: downloads)
    try await Self.playBook(world)
    await Self.queue([Self.row(1, Self.episode("a"))], in: world, reading)
    world.model.setUpNextAfterChapter(true)
    world.sync.stubPromoteStreamingSessionToLocalDownload(Self.prepared("book-1", source: .local))

    world.sync.holdRecordProgressTicks()
    world.player.pushProgress(Self.progress(at: 2_000, segmentEnd: .reached))
    await waitUntil("the chapter's end is shown") { world.model.phase == .paused }
    downloads.pushStatus(.completed, itemId: "book-1")
    await waitUntil("the files take over") { world.model.isStreamingSource == false }
    world.sync.stubStartSession(.success(Self.prepared("show", "a")))
    world.sync.releaseRecordProgressTicks()
    await waitUntil("the row starts") { world.model.loadedEpisodeID == "a" }

    #expect(world.model.loadedEpisodeID == "a")
  }

  // MARK: - Turning itself off

  @MainActor
  @Test("loading another title turns it off")
  func anotherTitleTurnsItOff() async throws {
    let (world, reading) = Self.makeWorld()
    try await Self.playBook(world)
    await Self.queue([Self.row(1, Self.episode("a"))], in: world, reading)
    world.model.setUpNextAfterChapter(true)
    #expect(world.model.upNextAfterChapter)

    world.sync.stubStartSession(.success(Self.prepared("book-2")))
    await world.model.start(itemID: "book-2")

    #expect(world.model.upNextAfterChapter == false)
  }

  @MainActor
  @Test("an empty Up Next turns it off and withdraws the stop")
  func emptyUpNextTurnsItOff() async throws {
    let (world, reading) = Self.makeWorld()
    try await Self.playBook(world)
    await Self.queue([Self.row(1, Self.episode("a"))], in: world, reading)
    let before = world.player.intents.count
    world.model.setUpNextAfterChapter(true)

    reading.push([])
    await waitUntil("the choice is withdrawn") { world.model.upNextAfterChapter == false }

    #expect(Self.chapterStops(world.player.intents.dropFirst(before)) == [true, false])
  }

  @MainActor
  @Test("a sleep timer's expiry turns it off and starts nothing")
  func sleepTimerExpiryTurnsItOff() async throws {
    let (world, reading) = Self.makeWorld()
    try await Self.playBook(world)
    await Self.queue([Self.row(1, Self.episode("a"))], in: world, reading)
    world.model.setUpNextAfterChapter(true)
    #expect(world.model.upNextAfterChapter)

    world.player.pushProgress(Self.progress(at: 2_000, sleepTimerExpiry: .expired))
    await waitUntil("the choice is withdrawn") { world.model.upNextAfterChapter == false }

    #expect(world.model.loadedItemID == "book-1")
    #expect(await world.queue.identities == [Self.episode("a")])
  }

  // MARK: - The playing queued chapter

  @MainActor
  @Test("a chapter row's start names the chapter Up Next already waits for")
  func chapterRowNamesThePlayingQueueChapter() async throws {
    let (world, _) = Self.makeWorld()
    let book = try #require(ListeningIdentity.audiobook(itemID: "book-1"))
    world.sync.stubStartSession(.success(Self.prepared("book-1")))
    await world.model.start(identity: book, queuedChapter: Self.queued(Self.chapterTwo))

    #expect(world.model.playingQueueChapter == Self.chapterTwo)

    world.player.pushProgress(Self.progress(at: 1_500))
    await waitUntil("the tick is applied") { world.model.currentTime == 1_500 }
    #expect(world.model.playingQueueChapter == Self.chapterTwo)

    world.player.pushProgress(Self.progress(at: 2_200, sequence: 2))
    await waitUntil("a position past the chapter clears it") {
      world.model.playingQueueChapter == nil
    }
  }

  @MainActor
  @Test("a whole-book start names no queued chapter")
  func wholeBookStartNamesNone() async throws {
    let (world, _) = Self.makeWorld()
    try await Self.playBook(world)
    #expect(world.model.playingQueueChapter == nil)
  }

  // MARK: - Fixtures

  /// A world whose Up Next front is fed by `reading`, as the store's observation feeds it in the
  /// app; the choice is refused while it is empty.
  @MainActor
  private static func makeWorld(downloads: FakeDownloadReading? = nil)
    -> (SmartListRunPlaybackModelTests.World, RootListeningQueueReading)
  {
    let reading = RootListeningQueueReading()
    let queue = RecordingListeningQueue()
    let continuation = FakeContinuationSource()
    let account = FakeAccountLifecycle()
    account.isAuthenticated = true
    let playback = PlaybackModelHarness(
      account: account, listeningQueue: queue, queueReading: reading, downloadReading: downloads,
      continuation: continuation)
    let world = SmartListRunPlaybackModelTests.World(
      model: playback.model, player: playback.player, sync: playback.sync, queue: queue,
      continuation: continuation, account: account)
    return (world, reading)
  }

  /// Up Next holds `rows`, both in the store the advance peeks and in the observed front.
  @MainActor
  private static func queue(
    _ rows: [ListeningQueueItem], in world: SmartListRunPlaybackModelTests.World,
    _ reading: RootListeningQueueReading
  ) async {
    await world.queue.configure(rows: rows)
    reading.push(rows)
    await waitUntil("Up Next's front is read") { world.model.queue.upNextFront == rows.first }
  }

  @MainActor
  private static func playBook(_ world: SmartListRunPlaybackModelTests.World) async throws {
    world.sync.stubStartSession(.success(Self.prepared("book-1")))
    await world.model.start(itemID: "book-1")
    #expect(world.model.loadedItemID == "book-1")
  }

  /// The retained bookmark a cold launch shows before anything is loaded. Call it after an await
  /// such as `queue`: the fake store's first, empty bookmark would otherwise replace it.
  @MainActor
  private static func show(
    _ itemID: String, episodeID: String? = nil, isFinished: Bool = false,
    in world: SmartListRunPlaybackModelTests.World
  ) {
    world.model.presentation.setDisplayedItem(
      PlaybackBookmark(
        serverItemId: itemID, episodeID: episodeID, title: itemID, author: nil,
        durationSeconds: 3_000, positionSeconds: 10, isFinished: isFinished))
    world.model.refreshNowPlayingIdentity()
  }

  private static func episode(_ id: String) -> ListeningIdentity {
    ListeningIdentity.podcastEpisode(itemID: "show", episodeID: id)!
  }

  private static func chapterStops(_ intents: some Sequence<PlayerIntent>) -> [Bool] {
    intents.compactMap {
      if case .setChapterStop(let isOn) = $0 { isOn } else { nil }
    }
  }

  private static func progress(
    at position: Double, sequence: Int = 1,
    segmentEnd: PlaybackProgressEvent.SegmentEnd = .none,
    sleepTimerExpiry: PlaybackProgressEvent.SleepTimerExpiry = .none
  ) -> PlaybackProgressEvent {
    PlaybackProgressEvent(
      sequence: sequence, itemId: "book-1", phase: segmentEnd == .reached ? .paused : .playing,
      currentTime: position, listenedDelta: 1, sleepTimerExpiry: sleepTimerExpiry,
      segmentEnd: segmentEnd)
  }

  private static func prepared(
    _ itemID: String, _ episodeID: String? = nil, source: PreparedPlaybackSource = .streaming
  ) -> PreparedPlayback {
    PlaybackFixture.prepared(
      itemID: itemID, episodeID: episodeID, startPosition: 0, duration: 3_000,
      tracks: [
        PlaybackFixture.track(
          index: 0, startOffset: 0, duration: 3_000,
          url: URL(string: "https://example.test/audio.mp3")!,
          mimeType: "audio/mpeg", title: itemID)
      ],
      chapters: [], source: source)
  }

  /// A chapter row the test never configures in the fake queue, so starting it consumes nothing.
  private static func queued(_ chapter: ListeningQueueChapter) -> ListeningQueueRowChapter {
    ListeningQueueRowChapter(rowID: 99, chapter: chapter)
  }

  private static func row(
    _ id: Int64, _ identity: ListeningIdentity, chapter: ListeningQueueChapter? = nil
  ) -> ListeningQueueItem {
    ListeningQueueItem(
      id: id, position: Int(id) - 1, identity: identity, primaryTitle: "Row \(id)",
      secondaryTitle: "Secondary", category: identity.episodeID == nil ? .audiobook : .podcast,
      isTombstone: false, chapter: chapter)
  }
}
