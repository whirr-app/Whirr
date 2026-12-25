import AppModel
import BackgroundTasks
import Foundation
import Synchronization
import TestSupport
import Testing

@testable import Whirr

/// Continued transcription: what a tap on Transcribe asks of the scheduler, and what the Live
/// Activity shows.
@MainActor
@Suite("Continued transcription", .serialized)
struct ContinuedTranscriptionTests {
  final class Scheduler: ContinuedTranscriptionScheduling {
    struct Submission: Equatable {
      let identifier: String
      let title: String
      let subtitle: String
    }

    private struct State {
      var registered: [String] = []
      var submitted: [Submission] = []
      var isRegistering = true
      var submitError: (any Error)?
    }

    private let state = Mutex(State())

    var registered: [String] { state.withLock { $0.registered } }
    var submitted: [Submission] { state.withLock { $0.submitted } }
    func refuseRegistration() { state.withLock { $0.isRegistering = false } }
    func failSubmit(with error: any Error) { state.withLock { $0.submitError = error } }

    func register(
      identifier: String, handler: @escaping @MainActor (BGContinuedProcessingTask) -> Void
    ) -> Bool {
      state.withLock {
        $0.registered.append(identifier)
        return $0.isRegistering
      }
    }

    func submit(identifier: String, title: String, subtitle: String) async throws {
      try state.withLock {
        $0.submitted.append(Submission(identifier: identifier, title: title, subtitle: subtitle))
        if let error = $0.submitError { throw error }
      }
    }
  }

  struct Refused: Error {}

  private func begin(
    _ scheduler: Scheduler, identifier: String = "com.remoteconcern.whirr.transcript.1",
    now: Date = Date(timeIntervalSince1970: 1_000)
  ) {
    ContinuedTranscription.begin(
      scheduler: scheduler, run: { _ in ListenerGrantReport(ending: .finished) },
      makeIdentifier: { identifier }, now: now)
  }

  @Test func theWildcardIsOneTheInfoPlistPermits() throws {
    let url = try #require(Bundle.main.url(forResource: "Info", withExtension: "plist"))
    let plist = try #require(NSDictionary(contentsOf: url))
    let permitted = plist["BGTaskSchedulerPermittedIdentifiers"] as? [String] ?? []
    #expect(permitted.contains(ContinuedTranscription.identifierPrefix + "*"))
  }

  @Test func aTapRegistersItsIdentifierOnceAndSubmitsGenericCopy() async {
    ContinuedTranscription.resetForTesting()
    defer { ContinuedTranscription.resetForTesting() }
    let scheduler = Scheduler()

    begin(scheduler)
    _ = await awaitCondition("submitted", until: { scheduler.submitted.isEmpty == false })

    #expect(scheduler.registered == ["com.remoteconcern.whirr.transcript.1"])
    #expect(
      scheduler.submitted == [
        .init(
          identifier: "com.remoteconcern.whirr.transcript.1", title: "Transcribing an episode",
          subtitle: "Whirr")
      ])
  }

  @Test func aSecondTapWhileATaskIsLiveSubmitsNothingMore() async {
    ContinuedTranscription.resetForTesting()
    defer { ContinuedTranscription.resetForTesting() }
    let scheduler = Scheduler()

    begin(scheduler)
    _ = await awaitCondition("submitted", until: { scheduler.submitted.isEmpty == false })
    begin(scheduler, identifier: "com.remoteconcern.whirr.transcript.2")
    // A submit happens in an unawaited task, so let one settle before proving none came.
    await awaitQuiescence("no second submit") { "\(scheduler.submitted.count)" }

    #expect(scheduler.registered.count == 1)
    #expect(scheduler.submitted.count == 1)
  }

  @Test func aTaskThatNeverStartsIsReplacedByALaterTap() async {
    ContinuedTranscription.resetForTesting()
    defer { ContinuedTranscription.resetForTesting() }
    let scheduler = Scheduler()

    begin(scheduler)
    _ = await awaitCondition("submitted", until: { scheduler.submitted.count == 1 })
    begin(
      scheduler, identifier: "com.remoteconcern.whirr.transcript.2",
      now: Date(timeIntervalSince1970: 1_000 + ContinuedTranscription.startWindow))
    _ = await awaitCondition("submitted again", until: { scheduler.submitted.count == 2 })

    #expect(ContinuedTranscription.live?.identifier == "com.remoteconcern.whirr.transcript.2")
  }

  @Test func aDeclinedSubmitLetsTheNextTapTryAgain() async {
    ContinuedTranscription.resetForTesting()
    defer { ContinuedTranscription.resetForTesting() }
    let scheduler = Scheduler()
    scheduler.failSubmit(with: Refused())

    begin(scheduler)
    _ = await awaitCondition("cleared", until: { ContinuedTranscription.live == nil })
    begin(scheduler, identifier: "com.remoteconcern.whirr.transcript.2")
    _ = await awaitCondition("submitted again", until: { scheduler.submitted.count == 2 })

    #expect(
      scheduler.registered
        == ["com.remoteconcern.whirr.transcript.1", "com.remoteconcern.whirr.transcript.2"])
  }

  @Test func aRefusedRegistrationSubmitsNothing() async {
    ContinuedTranscription.resetForTesting()
    defer { ContinuedTranscription.resetForTesting() }
    let scheduler = Scheduler()
    scheduler.refuseRegistration()

    begin(scheduler)
    await awaitQuiescence("no submit after a refused registration") { "\(scheduler.submitted.count)" }

    #expect(ContinuedTranscription.live == nil)
    #expect(scheduler.submitted.isEmpty)
  }

  @Test func aTaskEndingInTheBackgroundPausesAdSkipBeforeCompleting() async {
    var steps: [String] = []
    await ContinuedTranscription.end(
      success: true, isActive: false, pauseAnalysis: { steps.append("pause") },
      complete: { steps.append("complete \($0)") })
    #expect(steps == ["pause", "complete true"])
  }

  @Test func aTaskEndingWithWhirrOpenLeavesAdSkipRunning() async {
    var steps: [String] = []
    await ContinuedTranscription.end(
      success: false, isActive: true, pauseAnalysis: { steps.append("pause") },
      complete: { steps.append("complete \($0)") })
    #expect(steps == ["complete false"])
  }

  @Test func progressIsAThousandUnitsAnEpisode() {
    let units = ContinuedTranscription.units(
      for: ListenerGrantProgress(episodes: 2, completedFraction: 1.25, isHeld: false))
    #expect(units.total == 2_000)
    #expect(units.completed == 1_250)

    let none = ContinuedTranscription.units(
      for: ListenerGrantProgress(episodes: 0, completedFraction: 3, isHeld: false))
    #expect(none.total == 1_000)
    #expect(none.completed == 1_000)
  }

  @Test func theTitleCountsEpisodesAndNamesNone() {
    #expect(ContinuedTranscription.title(episodes: 1) == "Transcribing an episode")
    #expect(ContinuedTranscription.title(episodes: 3) == "Transcribing 3 episodes")
  }
}
