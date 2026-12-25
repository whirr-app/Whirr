import AdSkip
import Foundation
import ReaderCore
import TestSupport
import Testing

@testable import AppModel

/// `ReaderModel`'s pick-up actions: Read from here lands on the audio's place and offers the way
/// back; Listen from here plays from the first word on screen. Both stop with the reader.
@MainActor
@Suite struct ReaderModelPickUpTests {
  let scenario = PickUpScenario()

  private func position(_ href: String, _ progression: Double) -> ReadingPosition {
    ReadingPosition(href: href, progression: progression, totalProgression: 0.1)
  }

  // MARK: - Read from here

  @Test func readFromHereLandsOnTheLastWordHeardAndHighlightsThePassage() async {
    let reader = await PickUpReader(transcriber: narrating(scenario))
    await reader.read(at: position("chapter0.xhtml", 0.1))

    // 45 s before 1,000 s: book words 2,388 to 2,499, so elements e39 to e41.
    reader.model.readFromHere(ReaderPickUpRequest(source: scenario.source, playhead: 1_000))
    await reader.settle()

    #expect(reader.model.pickUp == nil)
    #expect(reader.renderer.goToTextElementIDs == ["e41"])
    await waitUntil { reader.renderer.highlightedTextElementIDs == ["e39", "e40", "e41"] }
  }

  @Test func aWrongMatchIsUndoneByBackToPage() async {
    let reader = await PickUpReader(transcriber: narrating(scenario))
    let origin = position("chapter0.xhtml", 0.1)
    await reader.read(at: origin)

    reader.model.readFromHere(ReaderPickUpRequest(source: scenario.source, playhead: 1_000))
    await reader.settle()
    #expect(reader.model.returnPoint?.position == origin)

    await reader.model.goBack()
    #expect(reader.renderer.goToPositions.last == origin)
  }

  @Test func audioFromAnotherEditionIsNotFoundAndTheReaderStays() async {
    let other = SyntheticBook(seed: 77, wordCount: 6_000)
    let reader = await PickUpReader(transcriber: narrating(scenario, words: other.words))

    reader.model.readFromHere(ReaderPickUpRequest(source: scenario.source, playhead: 1_000))
    await reader.settle()

    #expect(reader.model.pickUp == .notFound)
    #expect(reader.renderer.goToTextElementIDs.isEmpty)
    reader.model.dismissPickUp()
    #expect(reader.model.pickUp == nil)
  }

  @Test func aMissingSpeechModelIsOfferedThenTheActionRuns() async {
    let reader = await PickUpReader(transcriber: narrating(scenario), asset: .downloadable)

    reader.model.readFromHere(ReaderPickUpRequest(source: scenario.source, playhead: 1_000))
    await reader.settle()
    #expect(reader.model.pickUp == .needsAsset)
    #expect(reader.renderer.textElementReadCount == 0)

    reader.model.installPickUpAsset()
    await reader.settle()
    await reader.settle()

    #expect(reader.asset.installCount == 1)
    #expect(reader.model.pickUp == nil)
    #expect(reader.renderer.goToTextElementIDs == ["e41"])
  }

  @Test func noRecogniserSaysSo() async {
    let transcriber = narrating(scenario)
    let reader = await PickUpReader(transcriber: transcriber, asset: .unsupported)

    reader.model.readFromHere(ReaderPickUpRequest(source: scenario.source, playhead: 1_000))
    await reader.settle()

    #expect(reader.model.pickUp == .noRecogniser)
    #expect(transcriber.windows.isEmpty)
  }

  @Test func closingTheReaderMidRunReleasesTheRecogniser() async {
    let transcriber = LookBackCoordinatorTests.ScriptedTranscriber { _, _ in
      do { try await Task.sleep(for: .seconds(60)) } catch {}
      try Task.checkCancellation()
      return []
    }
    let reader = await PickUpReader(transcriber: transcriber)

    reader.model.readFromHere(ReaderPickUpRequest(source: scenario.source, playhead: 1_000))
    await waitUntil { await reader.gate.isHeldForTesting }
    #expect(reader.model.pickUp == .finding(.readFromHere))

    await reader.model.close()
    await reader.settle()

    #expect(await reader.gate.isHeldForTesting == false)
    #expect(reader.model.pickUp == nil)
    #expect(reader.model.pickUpBookText == nil)
  }

  @Test func aDRMProtectedBookOpensToItsDRMStateAndNeverPicksUp() async {
    let transcriber = narrating(scenario)
    let reader = await PickUpReader(transcriber: transcriber, openFailure: .drmProtected)
    #expect(reader.model.state == .drmProtected)

    reader.model.readFromHere(ReaderPickUpRequest(source: scenario.source, playhead: 1_000))
    await reader.settle()

    #expect(reader.model.pickUpTask == nil)
    #expect(reader.model.pickUp == nil)
    #expect(transcriber.windows.isEmpty)
  }

  // MARK: - Listen from here

  @Test func listenFromHerePlaysFromTheFirstWordOnScreen() async {
    let reader = await PickUpReader(transcriber: narrating(scenario))
    reader.renderer.firstVisibleText = BookTextLocation(elementID: "e50")
    #expect(reader.model.canListenFromHere)

    reader.model.listenFromHere()
    await reader.settle()

    // Book word 3,000 is spoken at 1,200 s.
    #expect(reader.audio.loadRequests == ["book-1"])
    #expect(reader.audio.plays.count == 1)
    #expect(abs((reader.audio.plays.first?.time ?? 0) - 1_200) < 0.5)
    #expect(reader.model.didStartListening)
    #expect(reader.model.pickUp == nil)
  }

  @Test func withoutAVisibleElementTheCurrentPositionIsTheTarget() async {
    let reader = await PickUpReader(transcriber: narrating(scenario))
    // chapter2.xhtml holds e40 to e59; e50 starts halfway through it.
    await reader.read(at: position("chapter2.xhtml", 0.5))

    reader.model.listenFromHere()
    await reader.settle()

    #expect(abs((reader.audio.plays.first?.time ?? 0) - 1_200) < 0.5)
  }

  @Test func probesThatHearNothingSpendTheBudgetAndPlayNothing() async {
    let transcriber = LookBackCoordinatorTests.ScriptedTranscriber { _, _ in [] }
    let reader = await PickUpReader(transcriber: transcriber)
    reader.renderer.firstVisibleText = BookTextLocation(elementID: "e50")

    reader.model.listenFromHere()
    await reader.settle()

    #expect(transcriber.windows.count == ListenFromHereSearch.budget)
    #expect(reader.model.pickUp == .notFound)
    #expect(reader.audio.plays.isEmpty)
    #expect(reader.model.didStartListening == false)
    #expect(await reader.gate.isHeldForTesting == false)
  }

  @Test func aBookThatCannotBeLoadedWithItsFilesFails() async {
    let transcriber = narrating(scenario)
    let reader = await PickUpReader(transcriber: transcriber)
    reader.renderer.firstVisibleText = BookTextLocation(elementID: "e50")
    reader.audio.source = nil

    reader.model.listenFromHere()
    await reader.settle()

    #expect(reader.model.pickUp == .failed)
    #expect(transcriber.windows.isEmpty)
  }

  /// Offered without the audio, which is
  /// asked for when chosen (`ReaderModelAudioRecoveryTests`). Nothing is probed meanwhile.
  @Test func listenFromHereIsOfferedWithoutTheAudioButProbesNothing() async {
    let reader = await PickUpReader(transcriber: narrating(scenario)) { audio in
      audio.isDownloaded = false
    }

    #expect(reader.model.canListenFromHere)
    reader.model.listenFromHere()
    await waitUntil { reader.model.pickUp == .needsAudio }
    #expect(reader.audio.loadRequests.isEmpty)
  }

  @Test func contentsEntriesPairWithAudioChaptersForTheFirstProbe() async {
    var source = scenario.source
    // The audio opens with 100 s of credits the book lacks; its chapters are titled as the book's.
    source = LookBackSource(
      itemID: source.itemID,
      tracks: [LookBackTrack(audio: .file(scenario.fileURL), startOffset: 0, duration: 2_500)],
      chapters: [
        .init(start: 0, title: "Opening Credits"), .init(start: 100, title: "Chapter 1"),
        .init(start: 1_540, title: "Chapter 2"),
      ])
    let shifted = LookBackCoordinatorTests.ScriptedTranscriber { [scenario] _, window in
      scenario.narration(TimeSpan(start: window.start - 100, end: window.end - 100)).map {
        TranscriptWord(text: $0.text, start: $0.start + 100, end: $0.end + 100)
      }
    }
    let toc = [
      TOCEntry(title: "Chapter 1", href: "chapter0.xhtml", depth: 0),
      TOCEntry(title: "Chapter 2", href: "chapter3.xhtml#c2", depth: 0),
    ]
    let reader = await PickUpReader(transcriber: shifted, toc: toc)
    reader.audio.source = source
    reader.renderer.firstVisibleText = BookTextLocation(elementID: "e70")

    reader.model.listenFromHere()
    await reader.settle()

    // Chapter 2 is book words 3,600 on and audio 1,540 s on; word 4,200 is a quarter through it,
    // so the first probe is centred on 100 + 4,200 × 0.4 s.
    #expect(shifted.windows.count == 1)
    #expect(abs((reader.audio.plays.first?.time ?? 0) - 1_780) < 0.5)
  }
}
