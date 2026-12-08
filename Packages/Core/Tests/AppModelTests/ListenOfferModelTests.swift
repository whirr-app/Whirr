import Foundation
import Persistence
import ReaderCore
import TestSupport
import Testing

@testable import AppModel

/// Item detail's listen offer. Book word `w` of the scenario is
/// spoken at `w × 0.4` s; its elements are 60 words each, twenty to a chapter file.
@MainActor
@Suite struct ListenOfferModelTests {
  private let scenario = PickUpScenario()

  // MARK: - Asking

  @Test func readingLaterAndAheadAsksOnPlay() async {
    let harness = ListenOfferHarness(transcriber: narrating(scenario))

    #expect(await harness.model.offersOnPlay(isFinished: false, isPlaying: false))
    #expect(harness.model.isOffering)
    // 0.5 against 0.25 of 40 minutes is 10 minutes.
    #expect(harness.model.listenOfferGap == 600)
    harness.model.cancel()
    #expect(harness.model.listenOfferGap == nil)
  }

  /// At 2× the same ten minutes of audio takes five to hear.
  @Test func theGapIsNamedAtTheBooksSpeed() async {
    let harness = ListenOfferHarness(transcriber: narrating(scenario))
    harness.audio.rate = 2

    #expect(await harness.model.offersOnPlay(isFinished: false, isPlaying: false))
    #expect(harness.model.listenOfferGap == 300)
  }

  @Test func listeningLastPlaysAsToday() async {
    let harness = ListenOfferHarness(
      transcriber: narrating(scenario),
      recency: StoredFormatRecency(
        lastListenedAt: ListenOfferHarness.readAt, lastReadAt: ListenOfferHarness.listenedAt,
        audioPosition: 600, durationSeconds: 2_400, ebookProgress: 0.5))

    #expect(await harness.model.offersOnPlay(isFinished: false, isPlaying: false) == false)
    #expect(harness.model.isOffering == false)
  }

  @Test func theSettingOffPlaysAsToday() async {
    let harness = ListenOfferHarness(transcriber: narrating(scenario), offersPickUp: false)

    #expect(await harness.model.offersOnPlay(isFinished: false, isPlaying: false) == false)
  }

  @Test func withoutTheSpeechModelOrTheEbookNothingIsAsked() async {
    let noModel = ListenOfferHarness(transcriber: narrating(scenario), asset: .downloadable)
    let noEbook = ListenOfferHarness(transcriber: narrating(scenario), ebook: .availableNotDownloaded)

    #expect(await noModel.model.offersOnPlay(isFinished: false, isPlaying: false) == false)
    #expect(await noEbook.model.offersOnPlay(isFinished: false, isPlaying: false) == false)
  }

  /// A Play that the stamps refuse waits for no async read.
  @Test func aRefusedPlayMakesNoAsyncRead() async {
    let harness = ListenOfferHarness(
      transcriber: narrating(scenario),
      recency: StoredFormatRecency(
        lastListenedAt: ListenOfferHarness.readAt, lastReadAt: ListenOfferHarness.listenedAt,
        audioPosition: 600, durationSeconds: 2_400, ebookProgress: 0.5))

    #expect(await harness.model.offersOnPlay(isFinished: false, isPlaying: false) == false)
    #expect(harness.audio.downloadChecks == 0)
  }

  @Test func aFinishedRowRefusesWhateverTheCallerSays() async {
    let harness = ListenOfferHarness(
      transcriber: narrating(scenario),
      recency: StoredFormatRecency(
        lastListenedAt: ListenOfferHarness.listenedAt, lastReadAt: ListenOfferHarness.readAt,
        audioPosition: 600, durationSeconds: 2_400, ebookProgress: 0.5, isFinished: true))

    #expect(await harness.model.offersOnPlay(isFinished: false, isPlaying: false) == false)
  }

  /// "A Trade of Blood" read and heard to the same sentence of
  /// Chapter 13, which the whole-book fractions called 20 minutes apart.
  @Test func theSamePlaceByChapterPlaysAsToday() async {
    let harness = ListenOfferHarness(
      transcriber: narrating(scenario), recency: Self.tradeOfBlood(ebookProgress: 0.38403755868544598))

    #expect(await harness.model.offersOnPlay(isFinished: false, isPlaying: false) == false)
    #expect(harness.model.listenOfferGap == nil)
  }

  @Test func aChapterAheadByChapterAsksAndNamesTheMappedGap() async throws {
    let harness = ListenOfferHarness(
      transcriber: narrating(scenario), recency: Self.tradeOfBlood(ebookProgress: 0.42816901408450703))

    #expect(await harness.model.offersOnPlay(isFinished: false, isPlaying: false))
    let gap = try #require(harness.model.listenOfferGap)
    #expect(abs(gap - (20_433.783 - 18_232)) < 0.01)
  }

  private static func tradeOfBlood(ebookProgress: Double) -> StoredFormatRecency {
    StoredFormatRecency(
      lastListenedAt: ListenOfferHarness.listenedAt, lastReadAt: ListenOfferHarness.readAt,
      audioPosition: 18_232, durationSeconds: FormatAlignmentTests.duration,
      ebookProgress: ebookProgress, audioChapters: FormatAlignmentTests.chapters,
      ebookContents: FormatAlignmentTests.contents)
  }

  // MARK: - Finding the place

  @Test func theAnchorsBlockIsPlayedExactly() async {
    let saved = ReadingPosition(href: "chapter2.xhtml", progression: 0.5, totalProgression: 0.5)
    let anchor = ReadingAnchor(position: saved, href: "chapter2.xhtml", cssSelector: "#p10")
    let harness = ListenOfferHarness(
      transcriber: narrating(scenario), saved: .position(saved), anchor: anchor,
      contents: .success(
        EPUBTextContents(
          elements: scenario.book.elements, chapters: [], positionHref: "chapter2.xhtml",
          anchorElementID: "e50")))

    await harness.listen()

    #expect(harness.text.requests.first?.place == anchor.map(EPUBTextPlace.anchor))
    // Book word 3,000 (e50) is spoken at 1,200 s.
    #expect(harness.audio.plays.count == 1)
    #expect(abs((harness.audio.plays.first?.time ?? 0) - 1_200) < 0.5)
    #expect(harness.model.status == nil)
  }

  @Test func withoutAnAnchorTheSavedPlaceIsSteppedBackOneBlock() async {
    let harness = ListenOfferHarness(transcriber: narrating(scenario))

    await harness.listen()

    // chapter2.xhtml at 0.5 is e50; one block back is e49, book word 2,940, at 1,176 s.
    #expect(
      harness.text.requests.first
        == FakeEPUBTextReading.Request(
          href: "chapter2.xhtml", place: nil, totalProgression: 0.5))
    #expect(abs((harness.audio.plays.first?.time ?? 0) - 1_176) < 0.5)
  }

  @Test func anAnchorTakenAtAnotherPlaceIsNotUsed() async {
    let earlier = ReadingPosition(href: "chapter1.xhtml", progression: 0.2, totalProgression: 0.2)
    let harness = ListenOfferHarness(
      transcriber: narrating(scenario),
      anchor: ReadingAnchor(position: earlier, href: "chapter1.xhtml", cssSelector: "#p4"))

    await harness.listen()

    #expect(harness.text.requests.first?.place == nil)
  }

  @Test func onlyATotalProgressionFallsBackToItsShare() async {
    let harness = ListenOfferHarness(
      transcriber: narrating(scenario), saved: .totalProgression(0.5),
      contents: .success(
        EPUBTextContents(
          elements: scenario.book.elements, chapters: [], positionHref: nil,
          anchorElementID: nil)))

    await harness.listen()

    // Word 2,999 is in e49; one block back is e48, book word 2,880, at 1,152 s.
    #expect(
      harness.text.requests.first
        == FakeEPUBTextReading.Request(href: nil, place: nil, totalProgression: 0.5))
    #expect(abs((harness.audio.plays.first?.time ?? 0) - 1_152) < 0.5)
  }

  @Test func aLocatedTotalProgressionStaysInItsResource() async {
    let harness = ListenOfferHarness(
      transcriber: narrating(scenario), saved: .totalProgression(0.5),
      contents: .success(
        EPUBTextContents(
          elements: scenario.book.elements, chapters: [], positionHref: nil,
          anchorElementID: nil,
          located: EPUBLocatedProgression(href: "chapter3.xhtml", progression: 0.25))))

    await harness.listen()

    // chapter3.xhtml at 0.25 is e65; one block back is e64, book word 3,840, at 1,536 s.
    #expect(abs((harness.audio.plays.first?.time ?? 0) - 1_536) < 0.5)
  }

  @Test func aSavedPositionOutranksItsLocatedShare() async {
    let harness = ListenOfferHarness(
      transcriber: narrating(scenario),
      contents: .success(
        EPUBTextContents(
          elements: scenario.book.elements, chapters: [], positionHref: "chapter2.xhtml",
          anchorElementID: nil,
          located: EPUBLocatedProgression(href: "chapter3.xhtml", progression: 0.25))))

    await harness.listen()

    #expect(abs((harness.audio.plays.first?.time ?? 0) - 1_176) < 0.5)
  }

  @Test func aServerLocationIsAskedForAndItsElementPlayedExactly() async {
    let cfi = "epubcfi(/6/8!/4/22)"
    let harness = ListenOfferHarness(
      transcriber: narrating(scenario), saved: .serverLocation(cfi: cfi, totalProgression: 0.5),
      contents: .success(
        EPUBTextContents(
          elements: scenario.book.elements, chapters: [], positionHref: nil,
          anchorElementID: "e50")))

    await harness.listen()

    #expect(
      harness.text.requests.first
        == FakeEPUBTextReading.Request(
          href: nil, place: .serverLocation(cfi), totalProgression: 0.5))
    #expect(abs((harness.audio.plays.first?.time ?? 0) - 1_200) < 0.5)
  }

  @Test func anUnresolvedServerLocationFallsBackToItsFraction() async {
    let harness = ListenOfferHarness(
      transcriber: narrating(scenario),
      saved: .serverLocation(cfi: "epubcfi(/6/8!/4/22)", totalProgression: 0.5),
      contents: .success(
        EPUBTextContents(
          elements: scenario.book.elements, chapters: [], positionHref: nil,
          anchorElementID: nil)))

    await harness.listen()

    // As `onlyATotalProgressionFallsBackToItsShare`: e48, at 1,152 s.
    #expect(abs((harness.audio.plays.first?.time ?? 0) - 1_152) < 0.5)
  }

  @Test func aDeviceAnchorIsNotSentForAServerRow() async {
    let earlier = ReadingPosition(href: "chapter1.xhtml", progression: 0.2, totalProgression: 0.2)
    let harness = ListenOfferHarness(
      transcriber: narrating(scenario),
      saved: .serverLocation(cfi: "epubcfi(/6/8!/4/22)", totalProgression: 0.5),
      anchor: ReadingAnchor(position: earlier, href: "chapter1.xhtml", cssSelector: "#p4"))

    await harness.listen()

    #expect(harness.text.requests.first?.place == .serverLocation("epubcfi(/6/8!/4/22)"))
  }

  // MARK: - Failing safely

  @Test func aProtectedBookNeverTouchesPlayback() async {
    let harness = ListenOfferHarness(
      transcriber: narrating(scenario), contents: .failure(.drmProtected))

    await harness.listen()

    #expect(harness.audio.loadRequests.isEmpty)
    #expect(harness.audio.plays.isEmpty)
    #expect(harness.model.status == .notFound)
  }

  @Test func noSavedPlaceNeverTouchesPlayback() async {
    let harness = ListenOfferHarness(transcriber: narrating(scenario), saved: nil)

    await harness.listen()

    #expect(harness.audio.loadRequests.isEmpty)
    #expect(harness.model.status == .notFound)
  }

  @Test func probesThatHearNothingSayNotFoundAndReleaseTheRecogniser() async {
    let transcriber = LookBackCoordinatorTests.ScriptedTranscriber { _, _ in [] }
    let harness = ListenOfferHarness(transcriber: transcriber)

    await harness.listen()

    #expect(transcriber.windows.count == ListenFromHereSearch.budget)
    #expect(harness.audio.plays.isEmpty)
    #expect(harness.model.status == .notFound)
    #expect(await harness.gate.isHeldForTesting == false)
    harness.model.dismissStatus()
    #expect(harness.model.status == nil)
  }

  @Test func audioThatCannotBeLoadedSaysNotFound() async {
    let harness = ListenOfferHarness(transcriber: narrating(scenario))
    harness.audio.source = nil

    await harness.listen()

    #expect(harness.audio.loadRequests == ["book-1"])
    #expect(harness.audio.plays.isEmpty)
    #expect(harness.model.status == .notFound)
  }

  @Test func leavingMidRunPlaysNothing() async {
    let harness = ListenOfferHarness(transcriber: narrating(scenario))

    harness.model.listenFromPage()
    #expect(harness.model.status == .finding)
    let run = harness.model.task
    harness.model.cancel()
    await run?.value

    #expect(harness.audio.plays.isEmpty)
    #expect(harness.model.status == nil)
    #expect(await harness.gate.isHeldForTesting == false)
  }

  // MARK: - Never backwards

  /// The chapter 8 case: the saved page (1,176 s) is well behind where the audio already is.
  @Test func aPlaceBehindTheLivePlayheadPlaysNothing() async {
    let harness = ListenOfferHarness(transcriber: narrating(scenario))
    harness.audio.playhead = 2_000

    await harness.listen()

    #expect(harness.audio.plays.isEmpty)
    #expect(harness.audio.loadRequests == ["book-1"])
    #expect(harness.model.status == .alreadyPast)
    harness.model.resumeListening()
    #expect(harness.audio.plays.first?.time == 2_000)
    #expect(harness.model.status == nil)
  }

  @Test func aPlaceWithinTheAllowancePlays() async {
    let harness = ListenOfferHarness(transcriber: narrating(scenario))
    harness.audio.playhead = 1_200

    await harness.listen()

    #expect(abs((harness.audio.plays.first?.time ?? 0) - 1_176) < 0.5)
    #expect(harness.model.status == nil)
  }

  /// The row's position is a floor even when the loaded playhead is earlier.
  @Test func theDecidedPositionIsAFloor() async {
    let harness = ListenOfferHarness(
      transcriber: narrating(scenario),
      recency: StoredFormatRecency(
        lastListenedAt: ListenOfferHarness.listenedAt, lastReadAt: ListenOfferHarness.readAt,
        audioPosition: 1_500, durationSeconds: 2_400, ebookProgress: 0.5))
    harness.audio.playhead = 0
    _ = await harness.model.offersOnPlay(isFinished: false, isPlaying: false)

    await harness.listen()

    #expect(harness.audio.plays.isEmpty)
    #expect(harness.model.status == .alreadyPast)
    harness.model.dismissStatus()
    #expect(harness.model.status == nil)
    #expect(harness.audio.plays.isEmpty)
  }

  @Test func withNoReferenceItPlays() async {
    let harness = ListenOfferHarness(transcriber: narrating(scenario))

    await harness.listen()

    #expect(harness.audio.plays.count == 1)
  }

  /// A long stepped-back paragraph must not trip the guard when the page is at the audio.
  @Test func theAllowanceCoversTheSteppedBackElement() {
    #expect(ListenOfferModel.allowance(steppedBackWords: 60) == 30)
    #expect(ListenOfferModel.allowance(steppedBackWords: 200) == 80)
    #expect(ListenOfferModel.reference(playhead: 10, decided: 20) == 20)
    #expect(ListenOfferModel.reference(playhead: 30, decided: nil) == 30)
    #expect(ListenOfferModel.reference(playhead: nil, decided: nil) == nil)
  }
}

/// The listen offer's decision.
@Suite struct ListenOfferPolicyTests {
  private static func inputs(
    listened: Double? = 1_000, read: Double? = 2_000, audio: Double? = 0.25,
    ebook: Double? = 0.5, model: Bool = true, finished: Bool = false, playing: Bool = false,
    aligned: Bool = false, duration: Double? = nil
  ) -> ListenOfferInputs {
    ListenOfferInputs(
      lastListenedAt: listened.map(Date.init(timeIntervalSince1970:)),
      lastReadAt: read.map(Date.init(timeIntervalSince1970:)), audioFraction: audio,
      ebookFraction: ebook, isAudioDownloaded: true, isEbookReady: true,
      isSpeechModelInstalled: model, isFinished: finished, isPlaying: playing,
      isAligned: aligned, durationSeconds: duration)
  }

  /// Aligned places need the page two minutes ahead; 0.5% of 36,000 s is 180 s.
  @Test func alignedPlacesNeedThePageTwoMinutesAhead() {
    #expect(
      ListenOfferPolicy.shouldOffer(
        Self.inputs(audio: 0.5, ebook: 0.5 + 119.0 / 36_000, aligned: true, duration: 36_000))
        == false)
    #expect(
      ListenOfferPolicy.shouldOffer(
        Self.inputs(audio: 0.5, ebook: 0.5 + 121.0 / 36_000, aligned: true, duration: 36_000)))
    #expect(
      ListenOfferPolicy.shouldOffer(
        Self.inputs(audio: 0.5, ebook: 0.5, aligned: false, duration: 36_000)))
  }

  @Test func readingAfterListeningAndAheadIsOffered() {
    #expect(ListenOfferPolicy.shouldOffer(Self.inputs()))
    #expect(ListenOfferPolicy.shouldOffer(Self.inputs(listened: nil)))
  }

  @Test func listeningLastOrNeverReadingIsNot() {
    #expect(ListenOfferPolicy.shouldOffer(Self.inputs(listened: 3_000)) == false)
    #expect(ListenOfferPolicy.shouldOffer(Self.inputs(read: nil)) == false)
  }

  /// Half a percent of the book, mirroring Read's margin.
  @Test func aPageBehindTheAudioIsNotOfferedBeyondTheMargin() {
    #expect(ListenOfferPolicy.shouldOffer(Self.inputs(audio: 0.504, ebook: 0.5)))
    #expect(ListenOfferPolicy.shouldOffer(Self.inputs(audio: 0.506, ebook: 0.5)) == false)
  }

  @Test func unknownPositionsAreNotOffered() {
    #expect(ListenOfferPolicy.shouldOffer(Self.inputs(audio: nil)) == false)
    #expect(ListenOfferPolicy.shouldOffer(Self.inputs(ebook: nil)) == false)
  }

  @Test func noModelFinishedOrPlayingIsNotOffered() {
    #expect(ListenOfferPolicy.shouldOffer(Self.inputs(model: false)) == false)
    #expect(ListenOfferPolicy.shouldOffer(Self.inputs(finished: true)) == false)
    #expect(ListenOfferPolicy.shouldOffer(Self.inputs(playing: true)) == false)
  }
}
