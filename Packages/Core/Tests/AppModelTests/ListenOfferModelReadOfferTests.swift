import Foundation
import Persistence
import ReaderCore
import TestSupport
import Testing

@testable import AppModel

/// Item detail's Read, after listening: asks before opening whether to go where the audio stopped.
@MainActor
@Suite struct ListenOfferModelReadOfferTests {
  private let scenario = PickUpScenario()

  private static let listenedLast = ReaderPickUpOfferInputs(
    lastListenedAt: Date(timeIntervalSince1970: 2_000),
    lastReadAt: Date(timeIntervalSince1970: 1_000), audioFraction: 0.4, ebookFraction: 0.1,
    isAudioDownloaded: true, durationSeconds: 3_600)

  private func harness(
    inputs: ReaderPickUpOfferInputs? = listenedLast, offersPickUp: Bool = true
  ) -> ListenOfferHarness {
    let harness = ListenOfferHarness(
      transcriber: narrating(scenario), offersPickUp: offersPickUp)
    harness.audio.offerInputs = inputs
    return harness
  }

  @Test func listeningLaterAndAheadAsksOnRead() async {
    let harness = harness()

    #expect(await harness.model.offersOnRead())
    #expect(harness.model.isOfferingRead)
    // Asking reads nothing and loads nothing.
    #expect(harness.audio.loadRequests.isEmpty)
    #expect(harness.text.requests.isEmpty)
  }

  @Test func readingLastOpensAsToday() async {
    var inputs = Self.listenedLast
    inputs.lastReadAt = Date(timeIntervalSince1970: 3_000)
    let readLast = harness(inputs: inputs)
    let noStamps = harness(inputs: nil)

    #expect(await readLast.model.offersOnRead() == false)
    #expect(readLast.model.isOfferingRead == false)
    #expect(await noStamps.model.offersOnRead() == false)
  }

  @Test func theSettingOffOpensAsToday() async {
    #expect(await harness(offersPickUp: false).model.offersOnRead() == false)
  }

  @Test func streamedAudioOrABookClearlyAheadIsNotAsked() async {
    var streamed = Self.listenedLast
    streamed.isAudioDownloaded = false
    var ahead = Self.listenedLast
    ahead.ebookFraction = 0.6

    #expect(await harness(inputs: streamed).model.offersOnRead() == false)
    #expect(await harness(inputs: ahead).model.offersOnRead() == false)
  }

  /// The two dialogs never stand together.
  @Test func askingOnReadAndOnPlayAreExclusive() async {
    let harness = harness()
    _ = await harness.model.offersOnPlay(isFinished: false, isPlaying: false)
    #expect(await harness.model.offersOnRead())
    #expect(harness.model.isOffering == false)
  }

  @Test func leavingItemDetailWithdrawsTheQuestion() async {
    let harness = harness()
    _ = await harness.model.offersOnRead()

    harness.model.cancel()

    #expect(harness.model.isOfferingRead == false)
    #expect(harness.model.readOfferGap == nil)
  }

  /// 0.4 against 0.1 of an hour is 18 minutes.
  @Test func theQuestionNamesHowFarTheAudioIsAhead() async {
    let harness = harness()
    _ = await harness.model.offersOnRead()
    #expect(abs((harness.model.readOfferGap ?? 0) - 1_080) < 0.01)

    var unknownLength = Self.listenedLast
    unknownLength.durationSeconds = nil
    let unknown = self.harness(inputs: unknownLength)
    _ = await unknown.model.offersOnRead()
    #expect(unknown.model.isOfferingRead)
    #expect(unknown.model.readOfferGap == nil)
  }

  /// 18 minutes of audio at 1.5× is 12 to hear.
  @Test func theQuestionNamesTheGapAtTheBooksSpeed() async {
    var inputs = Self.listenedLast
    inputs.playbackRate = 1.5
    let harness = self.harness(inputs: inputs)
    _ = await harness.model.offersOnRead()
    #expect(abs((harness.model.readOfferGap ?? 0) - 720) < 0.01)
  }
}
