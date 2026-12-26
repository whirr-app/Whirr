import Foundation
import Persistence
import PlayerCore
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

/// Moves made while the loaded title is being opened again, through the real player: it refuses to
/// move a stalled stream, and the server can take many seconds to open the next one.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PlaybackReopeningTests {
  private nonisolated static let second = PlaybackChapter(id: "2", title: "Two", start: 50, end: 100)

  @Test(
    arguments: [nil, "one"],
    [
      ([PlayerIntent.seek(toGlobalOffset: 70)], 70.0),
      ([.skip(by: 30)], 52),
      ([.skip(by: 30), .skip(by: 30)], 82),
      ([.seek(toGlobalOffset: 70), .skip(by: -10)], 60),
      ([.nextChapter], 50),
      ([.selectChapter(second), .skip(by: 5)], 55),
    ])
  func aMoveIsKept(episodeID: String?, then change: (moves: [PlayerIntent], place: Double)) async throws {
    let world = World(episodeID: episodeID)
    await world.model.start(itemID: "title", episodeID: episodeID)
    await world.stall(at: 22)

    let opening = await world.beginOpeningAgain(at: 22)
    for move in change.moves { await world.make(move) }
    #expect(world.model.currentTime == change.place, "the listener sees the move at once")
    world.sync.releaseStopSession()
    await opening.value

    #expect(world.player.state.globalPosition == change.place)
    #expect(world.player.state.isPlaybackIntended)
    await world.model.stop()
  }

  /// The Watch or another phone listened further while this one was stalled.
  @Test func aSkipCountsFromThePlaceTheTitleOpensAt() async {
    let world = World(episodeID: nil)
    await world.model.start(itemID: "title")
    await world.stall(at: 5)

    let opening = await world.beginOpeningAgain(at: 60)
    #expect(world.model.keepMoveWhileReopening(.skip(by: 30)))
    world.sync.releaseStopSession()
    await opening.value

    #expect(world.player.state.globalPosition == 90)
    await world.model.stop()
  }

  /// VoiceOver's step along the scrubber moves from where the title opens, and never finishes it.
  @Test(arguments: [(opensAt: 60.0, place: 90.0), (95, 100)])
  func aScrubberStepCountsFromThePlaceTheTitleOpensAt(opensAt: Double, place: Double) async {
    let world = World(episodeID: nil)
    await world.model.start(itemID: "title")
    await world.stall(at: 5)

    let opening = await world.beginOpeningAgain(at: opensAt)
    await world.model.adjust(itemID: "title", episodeID: nil, by: 30)
    world.sync.releaseStopSession()
    await opening.value

    #expect(world.player.state.globalPosition == place)
    #expect(world.player.state.phase != .ended)
    await world.model.stop()
  }

  @Test func aSkipPastAQueuedChaptersEndStillStopsThere() async throws {
    let world = World(episodeID: nil)
    let book = try #require(ListeningIdentity.audiobook(itemID: "title"))
    let chapter = ListeningQueueChapter(start: 0, end: 50, title: "One")
    await world.model.start(identity: book, queuedChapter: ListeningQueueRowChapter(rowID: 1, chapter: chapter))
    await world.stall(at: 40)

    let opening = await world.beginOpeningAgain(at: 40)
    #expect(world.model.keepMoveWhileReopening(.skip(by: 30)))
    world.sync.releaseStopSession()
    await opening.value

    #expect(world.player.state.globalPosition == 50)
    #expect(world.player.state.isPlaybackIntended == false)
    await world.model.stop()
  }

  enum SecondPlay: CaseIterable { case playButton, play }

  /// The server is slow, nothing seems to happen, and the listener presses Play again.
  @Test(arguments: [nil, "one"], SecondPlay.allCases)
  func aMoveSurvivesPlayPressedAgain(episodeID: String?, secondPlay: SecondPlay) async {
    let world = World(episodeID: episodeID)
    await world.model.start(itemID: "title", episodeID: episodeID)
    await world.pauseWhileBuffering(at: 22)
    let opening = await world.beginOpeningAgain(at: 22)
    #expect(world.model.keepMoveWhileReopening(.skip(by: 30)))

    let generation = world.model.playbackGeneration
    let again = Task {
      switch secondPlay {
      case .playButton: world.model.togglePlayPause()
      case .play: await world.model.play(itemID: "title", episodeID: episodeID)
      }
    }
    await waitUntil("the second Play starts afresh") { world.model.playbackGeneration > generation }
    world.sync.releaseStopSession()
    await opening.value
    await again.value
    await waitUntil { world.model.loadedPlaybackGeneration == world.model.playbackGeneration }

    #expect(world.player.state.globalPosition == 52)
    await world.model.stop()
  }

  enum OtherStart: CaseIterable {
    case fromTheStart, episodeFromTheStart, chosenPlace, queuedChapter, anotherTitle, afterClosing
  }

  @Test(arguments: OtherStart.allCases)
  func aMoveIsNotCarriedToAnotherKindOfStart(_ other: OtherStart) async throws {
    let episodeID = other == .episodeFromTheStart ? "one" : nil
    let world = World(episodeID: episodeID)
    let book = try #require(ListeningIdentity.audiobook(itemID: "title"))
    await world.model.start(itemID: "title", episodeID: episodeID)
    await world.pauseWhileBuffering(at: 22)
    let opening = await world.beginOpeningAgain(at: 22)
    #expect(world.model.keepMoveWhileReopening(.skip(by: 30)))
    if other == .anotherTitle { world.opens(itemID: "other", at: 22) }

    let generation = world.model.playbackGeneration
    let next = Task {
      switch other {
      case .fromTheStart: await world.model.start(itemID: "title", fromStart: true)
      case .episodeFromTheStart: await world.model.start(itemID: "title", episodeID: episodeID, fromStart: true)
      case .chosenPlace:
        await world.model.start(
          itemID: "title", episodeID: nil, fromStart: false, origin: .requested, forceFreshSession: false,
          expectedGeneration: nil, initialPosition: 10)
      case .queuedChapter:
        let chapter = ListeningQueueChapter(start: 50, end: 100, title: "Two")
        await world.model.start(identity: book, queuedChapter: ListeningQueueRowChapter(rowID: 1, chapter: chapter))
      case .anotherTitle: await world.model.start(itemID: "other")
      case .afterClosing:
        await world.model.close()
        await world.model.start(itemID: "title")
      }
    }
    switch other {
    case .fromTheStart, .queuedChapter:
      // These join the reopening already under way.
      await next.value
    case .episodeFromTheStart, .chosenPlace, .anotherTitle, .afterClosing:
      await waitUntil("the other start takes over") { world.model.playbackGeneration > generation }
    }
    world.sync.releaseStopSession()
    await opening.value
    await next.value

    let place: Double =
      switch other {
      case .fromTheStart, .episodeFromTheStart: 0
      case .chosenPlace: 10
      case .queuedChapter: 50
      case .anotherTitle, .afterClosing: 22
      }
    #expect(world.player.state.globalPosition == place)
    await world.model.stop()
  }

  @Test func playingFromAPlaceCountsAsAMove() async {
    let world = World(episodeID: nil)
    await world.model.start(itemID: "title")
    await world.stall(at: 22)

    let opening = await world.beginOpeningAgain(at: 22)
    world.model.play(fromGlobalOffset: 70)
    world.sync.releaseStopSession()
    await opening.value

    #expect(world.player.state.globalPosition == 70)
    #expect(world.player.state.isPlaybackIntended)
    await world.model.stop()
  }
}

@MainActor
private final class World {
  let engine = ReopeningEngine()
  let deadline = ReopeningDeadline()
  let player: PlayerController
  let sync = FakePlaybackSyncing()
  let model: PlaybackModel
  private let episodeID: String?

  init(episodeID: String?) {
    self.episodeID = episodeID
    player = PlayerController(engine: engine, clock: SystemPlaybackClock(), stallScheduler: deadline)
    model = PlaybackModel(
      sync: sync, player: player, account: FakeAccountLifecycle(), appLifecycle: FakeAppLifecycle(),
      bookmarkStore: FakePlaybackBookmarkStoring())
    sync.stubStartSession(.success(prepared(at: 0)))
  }

  /// Moves as the app's own controls do.
  func make(_ move: PlayerIntent) async {
    switch move {
    case .seek(let offset): model.seek(itemID: "title", toGlobalOffset: offset)
    case .skip(let delta): await model.skip(itemID: "title", episodeID: episodeID, by: delta)
    case .nextChapter, .previousChapter:
      await model.navigateChapter(
        itemID: "title", episodeID: episodeID, forward: move == .nextChapter,
        fallbackChapterMap: PlaybackChapterMap(chapters: []))
    default: #expect(model.keepMoveWhileReopening(move))
    }
  }

  /// Plays to `place`, where the stream stops answering.
  func stall(at place: Double) async {
    engine.send { .ready(generation: $0) }
    await waitUntil { self.model.phase == .playing }
    engine.send { .positionUpdated(generation: $0, localOffset: place) }
    engine.send { .buffering(generation: $0) }
    await waitUntil { self.player.state.phase == .buffering }
    deadline.expire()
    await waitUntil { self.model.phase == .stalled && self.model.currentTime == place }
  }

  /// Pauses while the stream waits for audio, so each Play opens the title again until it loads.
  func pauseWhileBuffering(at place: Double) async {
    engine.send { .ready(generation: $0) }
    await waitUntil { self.model.phase == .playing }
    engine.send { .positionUpdated(generation: $0, localOffset: place) }
    engine.send { .buffering(generation: $0) }
    await waitUntil { self.model.phase == .buffering }
    player.send(.pause)
    engine.send { .ready(generation: $0) }
    await waitUntil { self.model.phase == .paused && self.model.currentTime == place }
  }

  func opens(itemID: String, at place: Double) {
    sync.stubStartSession(.success(prepared(itemID: itemID, at: place)))
  }

  /// Play on the title, held before the server is asked. It will open at `place`.
  func beginOpeningAgain(at place: Double) async -> Task<Void, Never> {
    sync.stubStartSession(.success(prepared(at: place)))
    sync.holdStopSession()
    let opening = Task { await model.start(itemID: "title", episodeID: episodeID) }
    await sync.waitForCalls { $0.contains(.stopSession) }
    return opening
  }

  private func prepared(itemID: String = "title", at place: Double) -> PreparedPlayback {
    PlaybackFixture.prepared(
      itemID: itemID, episodeID: episodeID, startPosition: place,
      chapters: [
        PreparedPlaybackChapter(id: 1, start: 0, end: 50, title: "One"),
        PreparedPlaybackChapter(id: 2, start: 50, end: 100, title: "Two"),
      ])
  }
}

@MainActor
private final class ReopeningEngine: AudioEngine {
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

/// The wait for audio ends when the test says so.
@MainActor
private final class ReopeningDeadline: PlayerStallScheduling {
  let timeouts: AsyncStream<Int>
  private let continuation: AsyncStream<Int>.Continuation
  private var pending: Int?

  init() { (timeouts, continuation) = AsyncStream.makeStream() }

  func schedule(after seconds: Double, token: Int) { pending = token }
  func cancel() { pending = nil }
  func expire() { if let pending { continuation.yield(pending) } }
}
