import AdSkip
import Foundation
import Persistence
import Synchronization
import TestSupport
import Testing

@testable import AppModel

/// Overnight transcription: the background grant, the
/// filler claimant, the night's allowance, preemption and expiry.
extension EpisodeTranscriptCoordinatorTests {
  /// A coordinator with `episodes` local and conditions allowing, in the background.
  private func readyInTheBackground(_ fixture: Fixture, _ episodes: [AdSkipLocalEpisode]) async {
    await ready(fixture, episodes)
    await fixture.coordinator.setForeground(false)
  }

  private func overnight(
    _ fixture: Fixture, _ episodes: [AdSkipLocalEpisode], allowing seconds: Double = 100_000
  ) -> Task<OvernightTranscriptionReport, Never> {
    let identities = episodes.map(\.identity)
    return Task {
      await fixture.coordinator.transcribeOvernight(identities, audioSecondsAllowed: seconds)
    }
  }

  @Test func anOvernightRunTranscribesItsEpisodesInOrderInTheBackground() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    let two = episode("2", in: fixture)
    await readyInTheBackground(fixture, [one, two])

    let run = overnight(fixture, [one, two, one])
    #expect(try await fixture.session.call(0).url == one.fileURL)
    try await fixture.session.emit(.started(duration: 100), call: 0)
    try await fixture.session.emit(.finalized(words: [word("One", 1, 2)], through: 100), call: 0)
    await fixture.session.end(0)
    #expect(try await fixture.session.call(1).url == two.fileURL)
    try await fixture.session.emit(.started(duration: 50), call: 1)
    try await fixture.session.emit(.finalized(words: [word("Two", 1, 2)], through: 50), call: 1)
    await fixture.session.end(1)

    let report = await run.value
    #expect(
      report
        == OvernightTranscriptionReport(
          ending: .finished, started: [one.identity, two.identity], completed: 2, audioSeconds: 150))
    #expect(await fixture.coordinator.status(for: one.identity) == .complete)
    #expect(await fixture.coordinator.status(for: two.identity) == .complete)
    #expect(await fixture.coordinator.isTranscribingOvernight == false)
  }

  @Test func incompleteTranscriptsLeavesOutCompleteAndNonLocalEpisodes() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let done = episode("1", in: fixture)
    let open = episode("2", in: fixture)
    let gone = episode("3", in: fixture)
    await readyInTheBackground(fixture, [done, open])
    let run = overnight(fixture, [done])
    _ = try await fixture.session.call(0)
    try await fixture.session.emit(.started(duration: 10), call: 0)
    try await fixture.session.emit(.finalized(words: [word("One", 1, 2)], through: 10), call: 0)
    await fixture.session.end(0)
    _ = await run.value

    let left = await fixture.coordinator.incompleteTranscripts(
      among: [gone.identity, open.identity, done.identity])
    #expect(left == [open.identity])
    #expect(
      await fixture.coordinator.transcribedDownloads()
        == TranscribedDownloads(transcribed: 1, total: 2))
  }

  @Test func incompleteTranscriptsIsUnknownBeforeTheFirstCleanup() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    #expect(await fixture.coordinator.incompleteTranscripts(among: [one.identity]) == nil)
    #expect(await fixture.coordinator.transcribedDownloads() == nil)
  }

  @Test func withoutARunNothingStartsInTheBackground() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    await readyInTheBackground(fixture, [one])
    await fixture.coordinator.request(one.identity)
    await settle(fixture)
    #expect(fixture.session.callCount == 0)
  }

  @Test func aBackgroundRefusalEndsTheRunWithoutFailingTheEpisode() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    let two = episode("2", in: fixture)
    await readyInTheBackground(fixture, [one, two])
    fixture.session.failNextStart(with: Failure())

    let report = await overnight(fixture, [one, two]).value
    #expect(report.ending == .refused)
    #expect(report.started == [one.identity])
    #expect(try await fixture.store.record(for: one.identity) == nil)
    #expect(await fixture.coordinator.status(for: one.identity) == .notStarted)
    await settle(fixture)
    #expect(fixture.session.callCount == 1)
  }

  @Test func theNightsAllowanceStopsTheRunAtACheckpoint() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    let two = episode("2", in: fixture)
    await readyInTheBackground(fixture, [one, two])

    let run = overnight(fixture, [one, two], allowing: 30)
    _ = try await fixture.session.call(0)
    try await fixture.session.emit(.started(duration: 100), call: 0)
    try await fixture.session.emit(.finalized(words: [word("One", 1, 2)], through: 40), call: 0)

    let report = await run.value
    #expect(report.ending == .capReached)
    #expect(report.audioSeconds == 40)
    #expect(fixture.session.wasCancelled(0))
    #expect(try await fixture.store.record(for: one.identity)?.state == .partial)
    #expect(try await storedWords(fixture, one.identity) == ["One"])
    await settle(fixture)
    #expect(fixture.session.callCount == 1)
  }

  @Test func adSkipWaitingStopsTheFillerAtACheckpointAndGetsTheRecogniser() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    await readyInTheBackground(fixture, [one])

    let run = overnight(fixture, [one])
    _ = try await fixture.session.call(0)
    try await fixture.session.emit(.started(duration: 100), call: 0)
    try await fixture.session.emit(.finalized(words: [word("One", 1, 2)], through: 20), call: 0)
    let adSkip = Task {
      try await fixture.gate.acquire(for: .adSkip)
      await fixture.gate.release()
    }

    let report = await run.value
    #expect(report.ending == .preempted)
    try await adSkip.value
    #expect(try await storedWords(fixture, one.identity) == ["One"])
    await settle(fixture)
    #expect(fixture.session.callCount == 1)
  }

  @Test func cancellingTheRunSavesTheCheckpointBeforeItReturns() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    await readyInTheBackground(fixture, [one])

    let run = overnight(fixture, [one])
    _ = try await fixture.session.call(0)
    try await fixture.session.emit(.started(duration: 100), call: 0)
    try await fixture.session.emit(.finalized(words: [word("One", 1, 2)], through: 20), call: 0)
    run.cancel()

    let report = await run.value
    #expect(report.ending == .stopped)
    #expect(try await storedWords(fixture, one.identity) == ["One"])
    #expect(try await fixture.store.record(for: one.identity)?.state == .partial)

    // The next run resumes a pad before the first uncovered second.
    let next = overnight(fixture, [one])
    #expect(try await fixture.session.call(1).start == 15)
    next.cancel()
    _ = await next.value
  }

  @Test func theListenersRequestGoesAheadOfTheRunAndTheRunResumesAfter() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    let two = episode("2", in: fixture)
    await ready(fixture, [one, two])

    let run = overnight(fixture, [one])
    _ = try await fixture.session.call(0)
    try await fixture.session.emit(.started(duration: 100), call: 0)
    await fixture.coordinator.request(two.identity)
    await eventually("the first transcription to be cancelled") { fixture.session.wasCancelled(0) }
    #expect(try await fixture.session.call(1).url == two.fileURL)
    await fixture.session.end(1)
    #expect(try await fixture.session.call(2).url == one.fileURL)
    await fixture.session.end(2)

    let report = await run.value
    #expect(report.ending == .finished)
    #expect(report.completed == 1)
    #expect(await fixture.coordinator.status(for: two.identity) == .complete)
  }

  @Test func leavingTheForegroundDoesNotCheckpointAnOvernightSession() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    await ready(fixture, [one])

    let run = overnight(fixture, [one])
    _ = try await fixture.session.call(0)
    await fixture.coordinator.setForeground(false)
    await settle(fixture)
    #expect(fixture.session.wasCancelled(0) == false)
    await fixture.session.end(0)
    #expect(await run.value.ending == .finished)
  }

  @Test func aColdLaunchRunWaitsForTheFirstCleanupPass() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let one = episode("1", in: fixture)
    await fixture.coordinator.setPauseReason(nil)

    let run = overnight(fixture, [one])
    await eventually("the overnight pass to start transcribing") { await fixture.coordinator.isTranscribingOvernight }
    await settle(fixture)
    #expect(fixture.session.callCount == 0)

    await fixture.coordinator.setLocalEpisodes([one])
    _ = try await fixture.session.call(0)
    await fixture.session.end(0)
    #expect(await run.value.ending == .finished)
  }

  @Test func anEpisodeThatIsNotEligibleOrAlreadyCompleteIsSkipped() async throws {
    let fixture = try fixture()
    defer { fixture.cleanUp() }
    let english = episode("1", in: fixture)
    let french = episode("2", language: "fr", in: fixture)
    await readyInTheBackground(fixture, [english, french])

    let run = overnight(fixture, [french, english])
    #expect(try await fixture.session.call(0).url == english.fileURL)
    await fixture.session.end(0)
    let report = await run.value
    #expect(report.started == [english.identity])

    #expect(await overnight(fixture, [english]).value.started.isEmpty)
    #expect(fixture.session.callCount == 1)
  }
}
