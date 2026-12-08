import AdSkip
import Testing

@testable import AppModel

/// `PickUpFirstGuess` and `ListenFromHereSearch`: Listen from here's first probe and its loop.
@Suite struct PickUpFirstGuessTests {
  private func book(_ titles: [String], every words: Int = 1_000) -> [PickUpFirstGuess.BookChapter] {
    titles.enumerated().map { .init(title: $1, firstWord: $0 * words) }
  }

  private func audio(_ titles: [String], every seconds: Double = 400) -> [LookBackSource.Chapter] {
    titles.enumerated().map { .init(start: Double($0) * seconds, title: $1) }
  }

  @Test func titlesPairWhicheverWayTheNumberIsWritten() {
    let pairs = PickUpFirstGuess.pairs(
      book: book(["Chapter 1", "2", "Three", "Chapter Twelve"]),
      audio: audio(["One", "Chapter 2", "chapter three", "A Trade of Blood: Chapter 12"]))
    #expect(pairs.map(\.book) == [0, 1, 2, 3])
    #expect(pairs.map(\.audio) == [0, 1, 2, 3])
  }

  @Test func equalCountsAreNeverPairedByOrder() {
    // The Time Machine in PU.0: 17 entries on each side, no shared titles.
    let pairs = PickUpFirstGuess.pairs(
      book: book(["Imprint", "I", "II", "Epilogue"]),
      audio: audio(["Section 1", "Section 2", "Section 3", "Section 4"]))
    #expect(pairs.isEmpty)
  }

  @Test func anAmbiguousTitlePairsWithNothing() {
    let pairs = PickUpFirstGuess.pairs(
      book: book(["Interlude", "Chapter 1", "Interlude"]),
      audio: audio(["Interlude", "Chapter 1", "Interlude"]))
    #expect(pairs.map(\.book) == [1])
  }

  @Test func pairsOutOfOrderAreDropped() {
    let pairs = PickUpFirstGuess.pairs(
      book: book(["Chapter 1", "Chapter 2", "Chapter 3"]),
      audio: audio(["Chapter 1", "Chapter 3", "Chapter 2"]))
    #expect(pairs.count == 2)
  }

  @Test func aPairedChapterGivesAChapterRelativeGuessAndSpan() {
    let guess = PickUpFirstGuess.guess(
      target: 1_250, totalWords: 3_000,
      book: book(["Front matter", "Chapter 1", "Chapter 2"]),
      audio: [
        .init(start: 0, title: "Opening Credits"), .init(start: 30, title: "Chapter 1"),
        .init(start: 430, title: "Chapter 2"),
      ],
      duration: 830)
    #expect(guess.time == 30 + 0.25 * 400)
    #expect(guess.chapterSpan == 30...430)
  }

  @Test func unpairedChaptersFallBackToTheWordFraction() {
    let guess = PickUpFirstGuess.guess(
      target: 750, totalWords: 3_000, book: book(["I", "II", "III"]),
      audio: audio(["Track 01", "Track 02", "Track 03"]), duration: 1_200)
    #expect(guess.time == 300)
    #expect(guess.chapterSpan == nil)
  }

  @Test func noChaptersAtAllFallBackToTheWordFraction() {
    let guess = PickUpFirstGuess.guess(
      target: 1_500, totalWords: 3_000, book: [], audio: [], duration: 1_000)
    #expect(guess.time == 500)
  }
}

@Suite struct ListenFromHereSearchTests {
  let book = SyntheticBook(seed: 5, wordCount: 20_000)

  /// Book word w is spoken at `offset + w / rate`.
  private func probe(at start: Double, rate: Double = 2.5, offset: Double = 0) -> BookTextMatch? {
    let first = Int(((start - offset) * rate).rounded(.up))
    let last = Int(((start + ListenFromHereSearch.probeSeconds - offset) * rate).rounded(.down))
    guard first >= 0, last < book.words.count, last - first > 20 else { return nil }
    let words = (first...last).map {
      TranscriptWord(
        text: book.words[$0], start: offset + Double($0) / rate,
        end: offset + Double($0) / rate + 0.3)
    }
    return BookTextMatcher.match(words, in: book.text)
  }

  @Test func aProbeCoveringTheTargetAnswersAtOnce() throws {
    var search = ListenFromHereSearch(
      target: 5_000, guess: .init(time: 2_000, chapterSpan: nil), duration: 8_000)
    guard case .probe(let start) = search.firstStep else {
      Issue.record("no probe")
      return
    }
    #expect(start == 1_985)
    let step = search.record(probe(at: start))
    guard case .found(let time) = step else {
      Issue.record("\(step)")
      return
    }
    #expect(abs(time - 2_000) < 0.5)
    #expect(search.probesUsed == 1)
  }

  @Test func aDistantGuessIsCorrectedAtTheMeasuredRate() throws {
    // Narrated at 3 words a second after 40 s of credits; the guess assumed neither.
    var search = ListenFromHereSearch(
      target: 9_000, guess: .init(time: 2_600, chapterSpan: nil), duration: 8_000)
    var step = search.firstStep
    var answer: Double?
    while case .probe(let start) = step {
      step = search.record(probe(at: start, rate: 3, offset: 40))
      if case .found(let time) = step { answer = time }
    }
    let time = try #require(answer)
    #expect(abs(time - (40 + 3_000)) < 1)
    #expect(search.probesUsed <= 2)
  }

  @Test func aMissedProbeStepsOnWithinTheBudget() {
    var search = ListenFromHereSearch(
      target: 50, guess: .init(time: 0, chapterSpan: nil), duration: 8_000)
    #expect(search.firstStep == .probe(start: 0))
    #expect(search.record(nil) == .probe(start: 45))
    #expect(search.record(nil) == .probe(start: 90))
    #expect(search.record(nil) == .probe(start: 135))
    #expect(search.record(nil) == .exhausted)
  }

  @Test func probesStayInThePairedChapterUntilOneMatches() {
    var search = ListenFromHereSearch(
      target: 9_000, guess: .init(time: 1_000, chapterSpan: 900...1_100), duration: 8_000)
    #expect(search.firstStep == .probe(start: 985))
    // A miss stays clamped to the chapter.
    #expect(search.record(nil) == .probe(start: 1_030))
    #expect(search.record(nil) == .probe(start: 1_070))
    // A match lifts the clamp: it says where the book is, and outranks the pairing.
    let step = search.record(probe(at: 1_070))
    guard case .probe(let start) = step else {
      Issue.record("\(step)")
      return
    }
    #expect(start > 3_000)
  }
}
