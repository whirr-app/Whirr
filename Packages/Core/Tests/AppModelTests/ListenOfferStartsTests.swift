import Foundation
import Persistence
import TestSupport
import Testing

@testable import AppModel

/// Play's listen offer outside item detail: one ask at a time, a second
/// tap while finding is a way out, and an answer is remembered until the book is read again.
@MainActor
@Suite struct ListenOfferStartsTests {
  private let scenario = PickUpScenario()

  /// Counts the starts the coordinator ran.
  @MainActor
  final class Starts {
    private(set) var count = 0
    func start() async { count += 1 }
  }

  private func coordinator(_ harness: ListenOfferHarness) -> ListenOfferStarts {
    ListenOfferStarts { _ in harness.model }
  }

  private var listenedLast: StoredFormatRecency {
    StoredFormatRecency(
      lastListenedAt: ListenOfferHarness.readAt, lastReadAt: ListenOfferHarness.listenedAt,
      audioPosition: 600, durationSeconds: 2_400, ebookProgress: 0.5)
  }

  // MARK: - Deciding

  @Test func aRefusingPolicyStartsAtOnce() async {
    let harness = ListenOfferHarness(transcriber: narrating(scenario), recency: listenedLast)
    let starts = coordinator(harness)
    let started = Starts()

    starts.play(itemID: "book-1", start: started.start)
    await starts.decision?.value

    #expect(started.count == 1)
    #expect(harness.model.isOffering == false)
  }

  @Test func anAskingPolicyStartsNothingUntilResume() async {
    let harness = ListenOfferHarness(transcriber: narrating(scenario))
    let starts = coordinator(harness)
    let started = Starts()

    starts.play(itemID: "book-1", start: started.start)
    await starts.decision?.value

    #expect(started.count == 0)
    #expect(starts.offer?.isOffering == true)

    starts.resume()
    await starts.decision?.value
    #expect(started.count == 1)
    #expect(starts.offer?.isOffering == false)
  }

  @Test func aTapWhileDecidingIsDropped() async {
    let harness = ListenOfferHarness(transcriber: narrating(scenario), recency: listenedLast)
    let starts = coordinator(harness)
    let started = Starts()

    starts.play(itemID: "book-1", start: started.start)
    starts.play(itemID: "book-1", start: started.start)
    await starts.decision?.value

    #expect(started.count == 1)
  }

  @Test func cancelStartsNothing() async {
    let harness = ListenOfferHarness(transcriber: narrating(scenario))
    let starts = coordinator(harness)
    let started = Starts()

    starts.play(itemID: "book-1", start: started.start)
    await starts.decision?.value
    starts.cancel()
    starts.resume()
    await starts.decision?.value

    #expect(started.count == 0)
  }

  @Test func aReportingStartSaysHowTheAskEnded() async {
    let harness = ListenOfferHarness(transcriber: narrating(scenario))
    let starts = coordinator(harness)

    let resumed = Task { await starts.playReporting(itemID: "book-1") { true } }
    #expect(await awaitCondition("asked", until: { starts.offer?.isOffering == true }).isObserved)
    starts.resume()
    #expect(await resumed.value)

    harness.library.stubFormatRecency(
      StoredFormatRecency(
        lastListenedAt: ListenOfferHarness.listenedAt,
        lastReadAt: ListenOfferHarness.readAt.addingTimeInterval(60), audioPosition: 600,
        durationSeconds: 2_400, ebookProgress: 0.6),
      itemId: "book-1")
    let cancelled = Task { await starts.playReporting(itemID: "book-1") { true } }
    #expect(await awaitCondition("asked again", until: { starts.offer?.isOffering == true }).isObserved)
    starts.cancel()
    #expect(await cancelled.value == false)
  }

  @Test func aRefusedReportingStartReportsTheStartsResult() async {
    let harness = ListenOfferHarness(transcriber: narrating(scenario), recency: listenedLast)
    let starts = coordinator(harness)

    #expect(await starts.playReporting(itemID: "book-1") { false } == false)
    #expect(await starts.playReporting(itemID: "book-1") { true })
  }

  // MARK: - Finding

  @Test func aTapWhileFindingCancelsTheFindAndStarts() async {
    let harness = ListenOfferHarness(transcriber: narrating(scenario))
    let starts = coordinator(harness)
    let started = Starts()
    starts.play(itemID: "book-1", start: started.start)
    await starts.decision?.value

    starts.jump()
    #expect(harness.model.status == .finding)
    let run = harness.model.task
    starts.play(itemID: "book-1", start: started.start)
    await run?.value
    await starts.decision?.value

    #expect(started.count == 1)
    #expect(harness.audio.plays.isEmpty)
    #expect(harness.model.status == nil)
  }

  @Test func jumpFindsThePageAndPlaysIt() async {
    let harness = ListenOfferHarness(transcriber: narrating(scenario))
    let starts = coordinator(harness)
    let started = Starts()
    starts.play(itemID: "book-1", start: started.start)
    await starts.decision?.value

    starts.jump()
    await harness.model.task?.value

    #expect(started.count == 0)
    #expect(harness.audio.plays.count == 1)
  }

  // MARK: - Remembering an answer

  @Test func anAnsweredBookDoesNotAskAgainUntilItIsRead() async {
    let harness = ListenOfferHarness(transcriber: narrating(scenario))
    let starts = coordinator(harness)
    let started = Starts()
    starts.play(itemID: "book-1", start: started.start)
    await starts.decision?.value
    starts.resume()
    await starts.decision?.value

    // No listening tick was written: the row still says reading is newer.
    starts.play(itemID: "book-1", start: started.start)
    await starts.decision?.value
    #expect(started.count == 2)
    #expect(harness.model.isOffering == false)

    harness.library.stubFormatRecency(
      StoredFormatRecency(
        lastListenedAt: ListenOfferHarness.listenedAt,
        lastReadAt: ListenOfferHarness.readAt.addingTimeInterval(60), audioPosition: 600,
        durationSeconds: 2_400, ebookProgress: 0.6),
      itemId: "book-1")
    starts.play(itemID: "book-1", start: started.start)
    await starts.decision?.value
    #expect(started.count == 2)
    #expect(harness.model.isOffering)
  }

  // MARK: - Owning the model

  @Test func theModelIsKeptForItsBookAndDroppedForAnother() async {
    let harness = ListenOfferHarness(transcriber: narrating(scenario))
    var built: [String] = []
    let starts = ListenOfferStarts { itemID in
      built.append(itemID)
      return harness.model
    }
    let started = Starts()

    starts.play(itemID: "book-1", start: started.start)
    await starts.decision?.value
    // A Jump that loads the same book changes nothing.
    starts.nowPlayingChanged(itemID: "book-1")
    #expect(starts.offer != nil)
    starts.cancel()
    starts.play(itemID: "book-1", start: started.start)
    await starts.decision?.value
    #expect(built == ["book-1"])

    starts.nowPlayingChanged(itemID: "podcast-1")
    #expect(starts.offer == nil)
  }

  @Test func aHostGoingAwayCancelsAnUnansweredAsk() async {
    let harness = ListenOfferHarness(transcriber: narrating(scenario))
    let starts = coordinator(harness)
    let started = Starts()
    starts.play(itemID: "book-1", start: started.start)
    await starts.decision?.value

    starts.hostDismissed()
    starts.resume()
    await starts.decision?.value

    #expect(harness.model.isOffering == false)
    #expect(started.count == 0)
  }
}
