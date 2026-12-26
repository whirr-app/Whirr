import Foundation
import Persistence
import PlayerCore
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

/// The offline start gate: a start whose audio is not on disk, with no network path, is refused
/// before it touches the current session.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PlaybackModelOfflineStartGateTests {
  private typealias Fixtures = PlaybackModelTests

  @Test("a refused start leaves the playing local title active, loaded and recording")
  func refusalLeavesThePlayingTitleUntouched() async {
    let (model, player, sync, _, _) = Fixtures.makeModel()
    sync.stubStartSession(.success(Fixtures.preparedPlayback(startPosition: 0, source: .local)))
    await model.start(itemID: "item-1")
    let phase = model.phase
    let intentCount = player.intents.count
    let callCount = sync.calls.count
    model.isUnplayableOffline = { itemID, _ in itemID == "item-2" }

    await model.start(itemID: "item-2")

    #expect(model.activeItemID == "item-1")
    #expect(model.loadedItemID == "item-1")
    #expect(model.phase == phase)
    #expect(model.startFailureMessage == PlaybackCopy.unplayableOffline)
    #expect(model.startFailure?.origin == .requested)
    #expect(player.intents.count == intentCount, "no stop, load or play reaches the player")
    #expect(sync.calls.count == callCount, "no session start and no cadence notification")
  }

  @Test("a refusal does not consume the relaunch reconciliation")
  func refusalLeavesReconciliationPending() async {
    let (model, _, _, _, _) = Fixtures.makeModel()
    model.isUnplayableOffline = { _, _ in true }

    await model.start(itemID: "item-2")

    #expect(model.queue.hasReconciledRetainedIdentity == false)
  }

  @Test("an in-place resume of the active title is never refused")
  func inPlaceResumeSkipsTheGate() async {
    let (model, _, sync, _, _) = Fixtures.makeModel()
    sync.stubStartSession(.success(Fixtures.preparedPlayback(startPosition: 0, source: .local)))
    await model.start(itemID: "item-1")
    model.isUnplayableOffline = { _, _ in true }

    await model.start(itemID: "item-1")

    #expect(model.startFailure == nil)
    #expect(Fixtures.startSessionCount(sync.calls) == 1)
  }

  @Test("a forced fresh session of the active title, as Retry issues, is gated")
  func forcedFreshSessionIsGated() async {
    let (model, _, sync, _, _) = Fixtures.makeModel()
    sync.stubStartSession(.success(Fixtures.preparedPlayback(startPosition: 0, source: .local)))
    await model.start(itemID: "item-1")
    model.isUnplayableOffline = { _, _ in true }

    await model.start(
      itemID: "item-1", episodeID: nil, fromStart: false, origin: .requested,
      forceFreshSession: true, expectedGeneration: nil)

    #expect(model.startFailureMessage == PlaybackCopy.unplayableOffline)
    #expect(Fixtures.startSessionCount(sync.calls) == 1)
  }

  @Test("startReportingSuccess reports a refusal as failure")
  func startReportingSuccessIsFalseOnRefusal() async {
    let (model, _, _, _, _) = Fixtures.makeModel()
    model.isUnplayableOffline = { _, _ in true }

    #expect(await model.startReportingSuccess(itemID: "item-2", episodeID: nil) == false)
  }

  @Test("a nil predicate gates nothing")
  func nilPredicateBehavesAsToday() async {
    let (model, _, sync, _, _) = Fixtures.makeModel()
    sync.stubStartSession(.success(Fixtures.preparedPlayback(startPosition: 0)))

    await model.start(itemID: "item-1")

    #expect(model.startFailure == nil)
    #expect(model.activeItemID == "item-1")
  }

  @Test("a believed server outage never refuses a start")
  func serverUnreachableNeverRefuses() async {
    let (model, _, sync, _, _) = Fixtures.makeModel()
    let reading = FakeDownloadReading()
    let downloads = DownloadStatusStore(downloadReading: reading)
    reading.pushAudioPresence([:])
    reading.pushEpisodePresence([:])
    await waitUntil { downloads.hasResolvedAudioPresence }
    var reachability = ServerReachability.unreachable(.serverUnreachable, since: .now)
    model.isUnplayableOffline = OfflinePlayability.startGate(
      reachability: { reachability }, downloadStatus: downloads)
    sync.stubStartSession(.success(Fixtures.preparedPlayback(startPosition: 0)))

    await model.start(itemID: "item-1")
    #expect(model.startFailure == nil)

    reachability = .unreachable(.noNetworkPath, since: .now)
    await model.start(itemID: "item-2")
    #expect(model.startFailureMessage == PlaybackCopy.unplayableOffline)
  }

  @Test("a latched sleep-timer resume of a title whose audio is not on disk is refused")
  func latchedResumeIsGated() async {
    let (model, player, sync, _, _) = Fixtures.makeModel()
    sync.stubStartSession(.success(Fixtures.preparedPlayback(startPosition: 0, source: .local)))
    await model.start(itemID: "item-1")
    player.pushProgress(
      PlaybackProgressEvent(
        sequence: 1, itemId: "item-1", phase: .paused, currentTime: 10, listenedDelta: 0,
        sleepTimerExpiry: .expired))
    await waitUntil { model.nextPlayStartsFresh(itemID: "item-1", episodeID: nil) }
    model.isUnplayableOffline = { _, _ in true }

    #expect(model.resumeThroughFreshSessionIfNeeded())
    await waitUntil { model.startFailureMessage == PlaybackCopy.unplayableOffline }

    #expect(Fixtures.startSessionCount(sync.calls) == 1)
    #expect(model.loadedItemID == "item-1")
  }

  // MARK: - Automatic starts

  private typealias Runs = SmartListRunPlaybackModelTests

  @Test("a refused queue advance shows the title in the player with the offline reason")
  func refusedQueueAdvanceIsRecoverable() async throws {
    let world = Runs.makeWorld()
    let book2 = try #require(ListeningIdentity.audiobook(itemID: "book-2"))
    world.sync.stubStartSession(.success(Runs.prepared("book-1")))
    await world.model.start(itemID: "book-1")
    await world.queue.configure(rows: [Runs.row(1, book2)])
    world.model.isUnplayableOffline = { itemID, _ in itemID == "book-2" }

    world.player.pushProgress(Runs.ended("book-1"))
    await waitUntil { world.model.startFailure != nil }

    #expect(world.model.phase == .recoverableError)
    #expect(world.model.startFailure?.origin == .queueAdvance)
    #expect(world.model.startFailureMessage == PlaybackCopy.unplayableOffline)
    #expect(world.model.failedStartIdentity?.itemID == "book-2")
    #expect(world.model.nowPlayingIdentity == book2)
    #expect(await world.queue.identities == [book2], "a refused start leaves its row")
  }

  @Test("a queue advance passes over a title that can't play offline and leaves its row")
  func queueAdvanceSkipsAnUnplayableRow() async throws {
    let world = Runs.makeWorld()
    let book2 = try #require(ListeningIdentity.audiobook(itemID: "book-2"))
    let book3 = try #require(ListeningIdentity.audiobook(itemID: "book-3"))
    world.sync.stubStartSession(.success(Runs.prepared("book-1")))
    await world.model.start(itemID: "book-1")
    await world.queue.configure(rows: [Runs.row(1, book2), Runs.row(2, book3)])
    world.model.isUnplayableOffline = { itemID, _ in itemID == "book-2" }
    world.sync.stubStartSession(.success(Runs.prepared("book-3")))

    world.player.pushProgress(Runs.ended("book-1"))
    await waitUntil { world.model.loadedItemID == "book-3" }

    #expect(world.model.startFailure == nil)
    #expect(await world.queue.identities == [book2], "the passed-over row stays queued")
  }

  @Test("a list advance passes over an episode that can't play offline")
  func listAdvanceSkipsAnUnplayableEpisode() async throws {
    let world = Runs.makeWorld()
    await world.continuation.configure(
      run: Runs.run(anchor: "a"), next: [Runs.candidate("b"), Runs.candidate("c")])
    world.sync.stubStartSession(.success(Runs.prepared("show", "a")))
    await world.model.start(itemID: "show", episodeID: "a")
    world.model.isUnplayableOffline = { _, episodeID in episodeID == "b" }
    world.sync.stubStartSession(.success(Runs.prepared("show", "c")))

    world.player.pushProgress(Runs.ended("show", "a"))
    await waitUntil { world.model.loadedEpisodeID == "c" }

    #expect(world.model.startFailure == nil)
    #expect(await world.continuation.hasRun)
  }

  @Test("a refused list advance is recoverable and keeps the run")
  func refusedListAdvanceIsRecoverable() async throws {
    let world = Runs.makeWorld()
    await world.continuation.configure(run: Runs.run(anchor: "a"), next: [Runs.candidate("b")])
    world.sync.stubStartSession(.success(Runs.prepared("show", "a")))
    await world.model.start(itemID: "show", episodeID: "a")
    world.model.isUnplayableOffline = { _, episodeID in episodeID == "b" }

    world.player.pushProgress(Runs.ended("show", "a"))
    await waitUntil { world.model.startFailure != nil }

    #expect(world.model.phase == .recoverableError)
    #expect(world.model.startFailure?.origin == .listAdvance)
    #expect(world.model.startFailureMessage == PlaybackCopy.unplayableOffline)
    #expect(world.model.failedStartIdentity?.episodeID == "b")
    #expect(await world.continuation.hasRun)
  }

  @Test("Retry of a refused advance does not begin an earlier failed start's run")
  func refusedAdvanceForgetsAnEarlierRun() async throws {
    let world = Runs.makeWorld()
    let book2 = try #require(ListeningIdentity.audiobook(itemID: "book-2"))
    world.sync.stubStartSession(.failure(ListeningQueueFixtureFailure.failed))
    await world.model.start(itemID: "show", episodeID: "a", run: .begin(listID: 7))
    #expect(world.model.failedStartRun == .begin(listID: 7))
    world.model.isUnplayableOffline = { _, _ in true }

    await world.model.start(queueItem: Runs.row(1, book2), origin: .queueAdvance)
    #expect(world.model.failedStartRun == nil)

    world.model.isUnplayableOffline = { _, _ in false }
    world.sync.stubStartSession(.success(Runs.prepared("book-2")))
    #expect(world.model.retry())
    await waitUntil { world.model.loadedItemID == "book-2" }

    #expect(await world.continuation.recordedStarts.contains { $0.listID == 7 } == false)
  }

  @Test("a refused requested start ends no smart-list run")
  func refusedRequestedStartKeepsTheRun() async {
    let world = Runs.makeWorld()
    await world.continuation.configure(run: Runs.run(anchor: "a"), next: [])
    world.model.isUnplayableOffline = { _, _ in true }

    await world.model.start(itemID: "show", episodeID: "z")

    #expect(world.model.startFailureMessage == PlaybackCopy.unplayableOffline)
    #expect(await world.continuation.hasRun)
  }
}
