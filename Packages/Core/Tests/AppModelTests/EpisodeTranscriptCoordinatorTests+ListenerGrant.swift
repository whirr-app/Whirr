import AdSkip
import Foundation
import Persistence
import Synchronization
import TestSupport
import Testing

@testable import AppModel

/// The listener grant: the listener's requests run with the
/// app in the background while a task the listener started holds it.
extension EpisodeTranscriptCoordinatorTests {
  final class ProgressLog: Sendable {
    private let entries = Mutex<[ListenerGrantProgress]>([])
    var all: [ListenerGrantProgress] { entries.withLock { $0 } }
    var last: ListenerGrantProgress? { all.last }
    func append(_ progress: ListenerGrantProgress) { entries.withLock { $0.append(progress) } }
  }

  private func readyInTheBackground(_ fixture: Fixture, _ episodes: [AdSkipLocalEpisode]) async {
    await ready(fixture, episodes)
    await fixture.coordinator.setForeground(false)
  }

  private func grant(
    _ fixture: Fixture, _ episode: AdSkipLocalEpisode, log: ProgressLog = ProgressLog()
  ) -> Task<ListenerGrantReport, Never> {
    let identity = episode.identity
    return Task {
      await fixture.coordinator.runListenerRequestsInBackground(for: identity) { log.append($0) }
    }
  }

  @Test func aGrantAsksForItsEpisodeAndRunsItInTheBackground() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    await readyInTheBackground(fixture, [one])
    let log = ProgressLog()

    let run = grant(fixture, one, log: log)
    #expect(try await fixture.session.call(0).url == one.fileURL)
    try await fixture.session.emit(.started(duration: 100), call: 0)
    try await fixture.session.emit(.finalized(words: [word("One", 1, 2)], through: 50), call: 0)
    await eventually("progress to reach half") { log.last?.completedFraction == 0.5 }
    await fixture.session.end(0)

    #expect(await run.value == ListenerGrantReport(ending: .finished, completed: 1))
    #expect(await fixture.coordinator.status(for: one.identity) == .complete)
    #expect(await fixture.coordinator.isHoldingListenerGrant == false)
    #expect(log.last == ListenerGrantProgress(episodes: 1, completedFraction: 1, isHeld: false))
  }

  @Test func leavingTheForegroundDoesNotCheckpointASessionUnderAGrant() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    await ready(fixture, [one])

    let run = grant(fixture, one)
    _ = try await fixture.session.call(0)
    await fixture.coordinator.setForeground(false)
    await settle(fixture)
    #expect(fixture.session.wasCancelled(0) == false)
    await fixture.session.end(0)
    #expect(await run.value.ending == .finished)
  }

  @Test func cancellingTheGrantCheckpointsABackgroundSessionAndKeepsTheRequest() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    await readyInTheBackground(fixture, [one])

    let run = grant(fixture, one)
    _ = try await fixture.session.call(0)
    try await fixture.session.emit(.started(duration: 100), call: 0)
    try await fixture.session.emit(.finalized(words: [word("One", 1, 2)], through: 20), call: 0)
    run.cancel()

    #expect(await run.value == ListenerGrantReport(ending: .stopped))
    #expect(fixture.session.wasCancelled(0))
    #expect(try await storedWords(fixture, one.identity) == ["One"])
    #expect(await fixture.coordinator.status(for: one.identity) == .waiting(.queued, covered: 0.2))
    await settle(fixture)
    #expect(fixture.session.callCount == 1)

    // Back in the foreground it resumes a pad before the first uncovered second.
    await fixture.coordinator.setForeground(true)
    #expect(try await fixture.session.call(1).start == 15)
  }

  @Test func cancellingTheGrantLeavesAForegroundSessionRunning() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    await ready(fixture, [one])

    let run = grant(fixture, one)
    _ = try await fixture.session.call(0)
    run.cancel()
    #expect(await run.value.ending == .stopped)
    await settle(fixture)
    #expect(fixture.session.wasCancelled(0) == false)
  }

  @Test func aBackgroundRefusalEndsTheGrantWithoutFailingTheEpisode() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    await readyInTheBackground(fixture, [one])
    fixture.session.failNextStart(with: Failure())

    #expect(await grant(fixture, one).value.ending == .refused)
    #expect(try await fixture.store.record(for: one.identity) == nil)
    #expect(await fixture.coordinator.status(for: one.identity) == .waiting(.queued, covered: 0))
    await settle(fixture)
    #expect(fixture.session.callCount == 1)
  }

  @Test func aMissingSpeechAssetEndsTheGrantAsDeferred() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    await ready(fixture, [one])
    fixture.session.failNextStart(with: AdSkipAnalysisDeferred())

    #expect(await grant(fixture, one).value.ending == .deferred)
  }

  @Test func anEpisodeThatIsNotEligibleIsDroppedAtOnce() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let french = episode("1", language: "fr", in: fixture)
    await readyInTheBackground(fixture, [french])

    #expect(await grant(fixture, french).value == ListenerGrantReport(ending: .dropped, dropped: 1))
    #expect(fixture.session.callCount == 0)
  }

  @Test func anEpisodeAlreadyTranscribedFinishesAtOnce() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    await readyInTheBackground(fixture, [one])
    let first = grant(fixture, one)
    _ = try await fixture.session.call(0)
    await fixture.session.end(0)
    _ = await first.value

    #expect(await grant(fixture, one).value == ListenerGrantReport(ending: .finished, completed: 1))
    #expect(fixture.session.callCount == 1)
  }

  @Test func aRequestWhileTheGrantLastsJoinsIt() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    let two = episode("2", in: fixture)
    await readyInTheBackground(fixture, [one, two])
    let log = ProgressLog()

    let run = grant(fixture, one, log: log)
    _ = try await fixture.session.call(0)
    await fixture.coordinator.request(two.identity)
    await eventually("the progress log to count two episodes") { log.last?.episodes == 2 }
    await fixture.session.end(0)
    #expect(try await fixture.session.call(1).url == two.fileURL)
    await fixture.session.end(1)

    #expect(await run.value == ListenerGrantReport(ending: .finished, completed: 2))
    #expect(log.last == ListenerGrantProgress(episodes: 2, completedFraction: 2, isHeld: false))
  }

  @Test func withdrawingTheRequestDropsTheGrant() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    await readyInTheBackground(fixture, [one])

    let run = grant(fixture, one)
    _ = try await fixture.session.call(0)
    await fixture.coordinator.cancel(one.identity)
    #expect(await run.value == ListenerGrantReport(ending: .dropped, dropped: 1))
  }

  @Test func aFailedEpisodeDropsTheGrantAndProgressNeverGoesBackwards() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    await ready(fixture, [one])
    let log = ProgressLog()

    let run = grant(fixture, one, log: log)
    _ = try await fixture.session.call(0)
    try await fixture.session.emit(.started(duration: 100), call: 0)
    try await fixture.session.emit(.finalized(words: [word("One", 1, 2)], through: 50), call: 0)
    await eventually("progress to reach half") { log.last?.completedFraction == 0.5 }
    await fixture.session.end(0, throwing: Failure())

    #expect(await run.value == ListenerGrantReport(ending: .dropped, dropped: 1))
    let fractions = log.all.map(\.completedFraction)
    #expect(fractions == fractions.sorted())
  }

  @Test func aListenerRefusalAlsoEndsTheOvernightRun() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    let two = episode("2", in: fixture)
    await readyInTheBackground(fixture, [one, two])
    let night = Task {
      await fixture.coordinator.transcribeOvernight([one.identity], audioSecondsAllowed: 100_000)
    }
    _ = try await fixture.session.call(0)
    fixture.session.failNextStart(with: Failure())

    let run = grant(fixture, two)
    await eventually("the first transcription to be cancelled") { fixture.session.wasCancelled(0) }
    #expect(await run.value.ending == .refused)
    #expect(await night.value.ending == .refused)
  }

  @Test func aGrantThatMakesNoProgressStallsAndKeepsTheRequest() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    await readyInTheBackground(fixture, [one])
    await fixture.coordinator.setPauseReason(.thermal)
    let log = ProgressLog()

    let run = grant(fixture, one, log: log)
    await eventually("the hold to sleep once") { fixture.sleeper.pending >= 1 }
    #expect(log.last?.isHeld == true)
    fixture.sleeper.fireAll()

    #expect(await run.value.ending == .stalled)
    #expect(fixture.session.callCount == 0)
    #expect(await fixture.coordinator.status(for: one.identity) == .waiting(.held(.thermal), covered: 0))
  }

  @Test func aStalledGrantCheckpointsAHeldBackgroundSession() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    await readyInTheBackground(fixture, [one])

    let run = grant(fixture, one)
    _ = try await fixture.session.call(0)
    try await fixture.session.emit(.started(duration: 100), call: 0)
    try await fixture.session.emit(.finalized(words: [word("One", 1, 2)], through: 20), call: 0)
    await fixture.coordinator.setPauseReason(.thermal)
    // The grant's idle timer and the held session's pause timer.
    await eventually("the hold to sleep twice") { fixture.sleeper.pending >= 2 }
    fixture.sleeper.fireAll()

    #expect(await run.value.ending == .stalled)
    #expect(fixture.session.wasCancelled(0))
    #expect(try await storedWords(fixture, one.identity) == ["One"])
  }

  @Test func aSecondGrantWhileOneLastsReturnsStopped() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    let two = episode("2", in: fixture)
    await readyInTheBackground(fixture, [one, two])

    let run = grant(fixture, one)
    _ = try await fixture.session.call(0)
    #expect(await grant(fixture, two).value == ListenerGrantReport(ending: .stopped))
    await fixture.session.end(0)
    #expect(await run.value.ending == .finished)
  }

  @Test func aRequestQueuedBeforeTheGrantCountsTowardIt() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    let two = episode("2", in: fixture)
    await ready(fixture, [one, two])
    await fixture.coordinator.request(one.identity)
    _ = try await fixture.session.call(0)
    let log = ProgressLog()

    let run = grant(fixture, two, log: log)
    await eventually("the progress log to count two episodes") { log.last?.episodes == 2 }
    await fixture.coordinator.setForeground(false)
    await settle(fixture)
    #expect(fixture.session.wasCancelled(0) == false)
    await fixture.session.end(0)
    #expect(try await fixture.session.call(1).url == two.fileURL)
    await fixture.session.end(1)

    #expect(await run.value == ListenerGrantReport(ending: .finished, completed: 2))
  }

  @Test func aGrantEndingFirstLetsTheOvernightRunResume() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    let two = episode("2", in: fixture)
    await readyInTheBackground(fixture, [one, two])
    let night = Task {
      await fixture.coordinator.transcribeOvernight([two.identity], audioSecondsAllowed: 100_000)
    }
    _ = try await fixture.session.call(0)

    let run = grant(fixture, one)
    await eventually("the first transcription to be cancelled") { fixture.session.wasCancelled(0) }
    #expect(try await fixture.session.call(1).url == one.fileURL)
    await fixture.session.end(1)
    #expect(await run.value.ending == .finished)

    #expect(try await fixture.session.call(2).url == two.fileURL)
    await fixture.session.end(2)
    #expect(await night.value.ending == .finished)
  }

  @Test func anOvernightRunEndingFirstLeavesTheGrantsSessionRunning() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    let two = episode("2", in: fixture)
    await readyInTheBackground(fixture, [one, two])

    let run = grant(fixture, one)
    _ = try await fixture.session.call(0)
    let night = Task {
      await fixture.coordinator.transcribeOvernight([two.identity], audioSecondsAllowed: 100_000)
    }
    await eventually("the overnight pass to start transcribing") { await fixture.coordinator.isTranscribingOvernight }
    night.cancel()
    #expect(await night.value.ending == .stopped)
    await settle(fixture)
    #expect(fixture.session.wasCancelled(0) == false)

    await fixture.session.end(0)
    #expect(await run.value.ending == .finished)
    await settle(fixture)
    #expect(fixture.session.callCount == 1)
  }

  @Test func aColdGrantWaitsForTheFirstSweepThenAsksAgain() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    await fixture.coordinator.setPauseReason(nil)
    await fixture.coordinator.setForeground(false)

    let run = grant(fixture, one)
    await eventually("the listener grant to be held") { await fixture.coordinator.isHoldingListenerGrant }
    await settle(fixture)
    #expect(fixture.session.callCount == 0)

    await fixture.coordinator.setLocalEpisodes([one])
    _ = try await fixture.session.call(0)
    await fixture.session.end(0)
    #expect(await run.value == ListenerGrantReport(ending: .finished, completed: 1))
  }
}
