import Foundation
import Persistence
import PodcastFeeds
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

/// Native listening is credited to the device ledger from the coordinator's persisted writes
/// (native listening stats plan, NLS.2).
extension RSSPlaybackCoordinatorTests {

  // MARK: - Listening credit

  /// The throttle sums the held ticks' amounts, so each persisted write credits the listening
  /// since the previous one, once.
  @Test func mergedTicksCreditTheirSummedAmountOncePerPersistedWrite() async throws {
    let held = try await Self.makeHeldTick()
    #expect(try await Self.listened(held.fixture) == 0.5, "the first tick's write")

    for step in 1...25 {
      held.clock.advance(by: 0.5)
      await held.tick(12 + Double(step) * 0.5)
    }
    #expect(try await Self.listened(held.fixture) == 0.5, "nothing credits while ticks are held")
    held.clock.advance(by: 0.5)
    await held.tick(25.5)

    #expect(try await Self.listened(held.fixture) == 14, "0.5 + 27 merged ticks of 0.5")
    #expect(try await Self.ledgerRows(held.fixture) == 1)
  }

  @Test func aPauseCreditsTheHeldAmount() async throws {
    let held = try await Self.makeHeldTick()
    await held.coordinator.notifyPlaybackPhase(.paused)
    #expect(try await Self.listened(held.fixture) == 1)
  }

  @Test func quiescingForLogoutCreditsTheHeldAmount() async throws {
    let held = try await Self.makeHeldTick()
    await held.coordinator.quiesceForLogout()
    #expect(try await Self.listened(held.fixture) == 1)
  }

  /// A switch to another origin stops this coordinator, which saves the held tick while its
  /// identity is still installed.
  @Test func stoppingCreditsTheHeldAmountBeforeTheIdentityClears() async throws {
    let held = try await Self.makeHeldTick()
    try await held.coordinator.stopSession()
    #expect(try await Self.listened(held.fixture) == 1)
  }

  @Test func aReplacementStartCreditsTheOutgoingHeldAmount() async throws {
    let held = try await Self.makeHeldTick(
      episodes: [Self.episode(identityKey: "episode"), Self.episode(identityKey: "next")])
    _ = try await held.coordinator.startSession(itemID: held.fixture.itemID, episodeID: "next")
    #expect(try await Self.listened(held.fixture) == 1)
  }

  /// The position guard refuses the write, but the listener still heard the audio.
  @Test func aSuppressedNearZeroResetStillCredits() async throws {
    let fixture = try await Self.makeFixture(episodes: [Self.episode(identityKey: "episode")])
    let episodeID = try #require(fixture.episodeIDs["episode"])
    let stateStore = RSSEpisodeStateStore(database: fixture.database)
    _ = try await stateStore.recordTick(
      episodeId: episodeID, position: 100, finished: false, capturedSequence: 0,
      now: Self.date(50))
    let clock = FakeSyncClock(now: Self.date(100))
    let coordinator = Self.makeCoordinator(fixture: fixture, now: { clock.now() })
    _ = try await coordinator.startSession(itemID: fixture.itemID, episodeID: "episode")
    clock.advance(by: 5)

    await coordinator.recordProgressTick(
      itemID: fixture.itemID, episodeID: "episode", currentTime: 1, listenedDelta: 3,
      isFinished: false, isSeek: false)

    #expect(try await stateStore.fetchState(episodeId: episodeID)?.position == 100)
    #expect(try await Self.listened(fixture) == 3)
  }

  /// A stale sequence rolls the position write back; the credit is its own transaction.
  @Test func aStaleSequenceRefusalStillCredits() async throws {
    let fixture = try await Self.makeFixture(episodes: [Self.episode(identityKey: "episode")])
    let episodeID = try #require(fixture.episodeIDs["episode"])
    let stateStore = RSSEpisodeStateStore(database: fixture.database)
    let clock = FakeSyncClock(now: Self.date(100))
    let coordinator = Self.makeCoordinator(fixture: fixture, now: { clock.now() })
    _ = try await coordinator.startSession(itemID: fixture.itemID, episodeID: "episode")
    _ = try await stateStore.recordTick(
      episodeId: episodeID, position: 10, finished: false, capturedSequence: 0,
      now: Self.date(100))
    clock.advance(by: 10)

    await coordinator.recordProgressTick(
      itemID: fixture.itemID, episodeID: "episode", currentTime: 20, listenedDelta: 10,
      isFinished: false, isSeek: false)

    #expect(try await stateStore.fetchState(episodeId: episodeID)?.position == 10)
    #expect(try await Self.listened(fixture) == 10)
  }

  /// Nothing bounds a single player delta, so a clock jump or a suspension gap could invent
  /// listening. A credit is held to the wall time since the stream's previous credit, plus slack.
  @Test func aCreditIsClampedToTheElapsedWallTime() async throws {
    let fixture = try await Self.makeFixture(episodes: [Self.episode(identityKey: "episode")])
    let clock = FakeSyncClock(now: Self.date(100))
    let coordinator = Self.makeCoordinator(fixture: fixture, now: { clock.now() })
    _ = try await coordinator.startSession(itemID: fixture.itemID, episodeID: "episode")

    clock.advance(by: 3)
    await coordinator.recordProgressTick(
      itemID: fixture.itemID, episodeID: "episode", currentTime: 60, listenedDelta: 60,
      isFinished: false, isSeek: false)
    #expect(try await Self.listened(fixture) == 5, "3 s elapsed plus 2 s of slack")

    clock.advance(by: 20)
    await coordinator.recordProgressTick(
      itemID: fixture.itemID, episodeID: "episode", currentTime: 70, listenedDelta: 10,
      isFinished: false, isSeek: false)
    #expect(try await Self.listened(fixture) == 15, "an amount inside the window is kept whole")
  }

  @Test func aZeroAmountSavesThePositionAndCreditsNothing() async throws {
    let fixture = try await Self.makeFixture(episodes: [Self.episode(identityKey: "episode")])
    let episodeID = try #require(fixture.episodeIDs["episode"])
    let coordinator = Self.makeCoordinator(fixture: fixture)
    _ = try await coordinator.startSession(itemID: fixture.itemID, episodeID: "episode")

    await coordinator.recordProgressTick(
      itemID: fixture.itemID, episodeID: "episode", currentTime: 48, listenedDelta: 0,
      isFinished: false, isSeek: false)

    #expect(
      try await RSSEpisodeStateStore(database: fixture.database).fetchState(episodeId: episodeID)?
        .position == 48)
    #expect(try await Self.ledgerRows(fixture) == 0)
  }

  /// An Audiobookshelf item never installs an RSS identity, so its ticks never reach the ledger.
  @Test func anAudiobookshelfItemNeverCredits() async throws {
    let fixture = try await Self.makeFixture(episodes: [Self.episode(identityKey: "episode")])
    let coordinator = Self.makeCoordinator(fixture: fixture)
    await #expect(throws: RSSPlaybackCoordinatorError.notAnRSSItem(itemID: "abs-item")) {
      try await coordinator.startSession(itemID: "abs-item", episodeID: "episode")
    }

    await coordinator.recordProgressTick(
      itemID: "abs-item", episodeID: "episode", currentTime: 48, listenedDelta: 11,
      isFinished: false, isSeek: false)

    #expect(try await Self.ledgerRows(fixture) == 0)
  }

  /// Promotion swaps the file beneath the same identity and leaves the throttle alone, so the
  /// amount held across it is credited exactly once.
  @Test func promotionMidHoldNeitherLosesNorDoublesTheHeldAmount() async throws {
    let fixture = try await Self.makeFixture(episodes: [Self.episode(identityKey: "episode")])
    let episodeID = try #require(fixture.episodeIDs["episode"])
    let clock = FakeSyncClock(now: Self.date(100))
    let (coordinator, root, _) = try await Self.streamThenCompleteDownload(
      fixture: fixture, episodeID: episodeID, localDuration: 120, now: { clock.now() })
    defer { try? FileManager.default.removeItem(at: root) }
    await coordinator.notifyPlaybackPhase(.playing)
    await coordinator.recordProgressTick(
      itemID: fixture.itemID, episodeID: "episode", currentTime: 10, listenedDelta: 0.5,
      isFinished: false, isSeek: false)
    clock.advance(by: 2)
    await coordinator.recordProgressTick(
      itemID: fixture.itemID, episodeID: "episode", currentTime: 12, listenedDelta: 2,
      isFinished: false, isSeek: false)

    let promoted = await coordinator.promoteStreamingSessionToLocalDownload(
      itemID: fixture.itemID, episodeID: "episode", currentPosition: 12, streamedDuration: 120)
    #expect(promoted?.source == .local)
    clock.advance(by: 1)
    await coordinator.recordProgressTick(
      itemID: fixture.itemID, episodeID: "episode", currentTime: 13, listenedDelta: 1,
      isFinished: false, isSeek: false)
    await coordinator.notifyPlaybackPhase(.paused)

    #expect(try await Self.listened(fixture) == 3.5)
  }

  // MARK: - Helpers

  static func listened(_ fixture: Fixture) async throws -> Double {
    try await NativeListeningLedgerStore(database: fixture.database)
      .totals(calendar: Self.utcCalendar).totalSeconds
  }

  static func ledgerRows(_ fixture: Fixture) async throws -> Int {
    try await fixture.database.readAsync { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM nativeListeningDay") ?? 0
    }
  }
}
