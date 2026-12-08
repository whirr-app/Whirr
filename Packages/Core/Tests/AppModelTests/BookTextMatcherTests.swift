import AdSkip
import ReaderCore
import Testing

@testable import AppModel

/// `BookTextNormaliser`: one vocabulary for book text and recognised speech.
@Suite struct BookTextNormaliserTests {
  @Test func caseDiacriticsAndPunctuationFold() {
    #expect(BookTextNormaliser.words("Café, NAÏVE—“déjà vu!”") == ["cafe", "naive", "deja", "vu"])
  }

  @Test func apostrophesJoinAndHyphensSplit() {
    #expect(BookTextNormaliser.words("Don’t well-known o'clock") == ["dont", "well", "known", "oclock"])
  }

  @Test func numbersBecomeWordsWhicheverWayTheyAreWritten() {
    let expected = ["twenty", "three"]
    #expect(BookTextNormaliser.words("23") == expected)
    #expect(BookTextNormaliser.words("twenty-three") == expected)
    #expect(BookTextNormaliser.words("Twenty three") == expected)
    #expect(BookTextNormaliser.words("1,204") == ["one", "thousand", "two", "hundred", "four"])
    #expect(BookTextNormaliser.words("100") == ["one", "hundred"])
  }

  @Test func ordinalsBecomeOrdinalWords() {
    #expect(BookTextNormaliser.words("1st") == ["first"])
    #expect(BookTextNormaliser.words("22nd") == ["twenty", "second"])
    #expect(BookTextNormaliser.words("40th") == ["fortieth"])
    #expect(BookTextNormaliser.words("12th") == ["twelfth"])
  }

  @Test func theVariantTableFoldsSpellingsAndContractions() {
    #expect(BookTextNormaliser.words("colour") == BookTextNormaliser.words("color"))
    #expect(BookTextNormaliser.words("Mr Smith") == ["mister", "smith"])
    #expect(BookTextNormaliser.words("gonna") == BookTextNormaliser.words("going to"))
    #expect(BookTextNormaliser.words("towards the centre") == ["toward", "the", "center"])
  }

  @Test func expandedWordsKeepTheirSourceToken() {
    let words = BookTextNormaliser.words(of: ["at", "23", "o'clock"])
    #expect(words.map(\.word) == ["at", "twenty", "three", "oclock"])
    #expect(words.map(\.source) == [0, 1, 1, 2])
  }
}

/// `BookTextMatcher`: shingles find the region, the alignment places the landing word.
@Suite struct BookTextMatcherTests {
  let book = SyntheticBook(seed: 7, wordCount: 30_000)

  @Test func aCleanTranscriptLandsOnItsLastWord() throws {
    let text = book.text
    let match = try #require(BookTextMatcher.match(book.transcript(12_000..<12_110), in: text))
    #expect(match.landing == 12_109)
    #expect(match.first == 12_000)
    #expect(match.confidence > 1.5)
    #expect(text.location(ofWord: match.landing) == BookTextLocation(elementID: "e201", wordOffset: 49))
  }

  /// An unrecognised tail aligns to nothing, so the landing is the last word that aligned (§4.1
  /// step 5): within two words, as PU.0 measured, never a sentence early.
  @Test func aMisheardTailLandsWithinTwoWords() throws {
    var words = Array(book.words[5_000..<5_110])
    words[words.count - 1] = "dinnerz"
    words[words.count - 2] = "ozzy"
    let match = try #require(
      BookTextMatcher.match(SyntheticBook.timed(words), in: book.text))
    #expect(match.landing >= 5_107)
    #expect(match.landing <= 5_109)
  }

  @Test func aMisheardNameAsTwoWordsCostsOneWordNotTheLanding() throws {
    var words = Array(book.words[8_000..<8_110])
    // One book word heard as two, mid-transcript, and near the end.
    words.replaceSubrange(50...50, with: ["dinner", "oz"])
    words.replaceSubrange(105...105, with: ["fooq", "barq"])
    let match = try #require(BookTextMatcher.match(SyntheticBook.timed(words), in: book.text))
    #expect(abs(match.landing - 8_109) <= 1)
  }

  @Test func droppedAndInsertedWordsAreTolerated() throws {
    let words = corrupted(Array(book.words[20_000..<20_110]), rate: 0.15, seed: 3)
    let match = try #require(BookTextMatcher.match(SyntheticBook.timed(words), in: book.text))
    #expect(abs(match.landing - 20_109) <= 2)
  }

  @Test(arguments: [0.1, 0.2, 0.3])
  func corruptionUpToThirtyPercentStillPlaces(rate: Double) {
    var placed = 0
    let text = book.text
    for seed in 0..<20 {
      let start = 1_000 + Int(seed) * 1_400
      let words = corrupted(Array(book.words[start..<(start + 110)]), rate: rate, seed: UInt64(seed))
      if let match = BookTextMatcher.match(SyntheticBook.timed(words), in: text) {
        #expect(abs(match.landing - (start + 109)) <= 3)
        placed += 1
      }
    }
    #expect(placed >= 18)
  }

  @Test func aDifferentTextIsRefused() {
    let other = SyntheticBook(seed: 99, wordCount: 2_000)
    #expect(BookTextMatcher.match(other.transcript(500..<610), in: book.text) == nil)
  }

  @Test func aLooselySimilarTextIsRefusedByTheConfidenceFloor() {
    // Every third word shared, in order: shingles of the shared words never line up, so the
    // region search finds nothing; and where a chain could form, the alignment scores too low.
    var words = Array(book.words[3_000..<3_110])
    for index in words.indices where index % 3 != 0 { words[index] = "qq\(index)" }
    #expect(BookTextMatcher.match(SyntheticBook.timed(words), in: book.text) == nil)
  }

  @Test func aRepeatedPassageIsRefusedWithoutAHintAndPlacedWithOne() throws {
    var repeated = book
    let passage = Array(book.words[2_000..<2_110])
    repeated.words.replaceSubrange(25_000..<25_110, with: passage)
    let text = repeated.text
    let transcript = SyntheticBook.timed(passage)
    #expect(BookTextMatcher.match(transcript, in: text) == nil)
    let near = try #require(BookTextMatcher.match(transcript, in: text, hint: 24_000))
    #expect(near.landing == 25_109)
    let early = try #require(BookTextMatcher.match(transcript, in: text, hint: 1_000))
    #expect(early.landing == 2_109)
  }

  @Test func anEquidistantHintDoesNotChoose() {
    var repeated = book
    let passage = Array(book.words[2_000..<2_110])
    repeated.words.replaceSubrange(12_000..<12_110, with: passage)
    #expect(
      BookTextMatcher.match(SyntheticBook.timed(passage), in: repeated.text, hint: 7_000) == nil)
  }

  @Test func segmentsShorterThanTheTranscriptAreSpanned() throws {
    let short = SyntheticBook(seed: 11, wordCount: 5_000, paragraphLength: 8)
    let text = short.text
    let match = try #require(BookTextMatcher.match(short.transcript(1_000..<1_110), in: text))
    let ids = text.elementIDs(spanning: match.first...match.landing)
    #expect(ids.first == "e125")
    #expect(ids.last == "e138")
  }

  @Test func aSegmentLongerThanTheTranscriptPlacesTheWordWithinIt() throws {
    let long = SyntheticBook(seed: 13, wordCount: 5_000, paragraphLength: 400)
    let text = long.text
    let match = try #require(BookTextMatcher.match(long.transcript(1_500..<1_610), in: text))
    #expect(text.location(ofWord: match.landing) == BookTextLocation(elementID: "e4", wordOffset: 9))
  }

  @Test func tooShortATranscriptIsRefused() {
    #expect(BookTextMatcher.match(book.transcript(100..<108), in: book.text) == nil)
  }

  @Test func theMatchTimesBookWordsFromTheAlignedWords() throws {
    let match = try #require(
      BookTextMatcher.match(book.transcript(9_000..<9_110, start: 600), in: book.text))
    #expect(match.time(ofBookWord: 9_050) == 620)
    #expect(match.time(ofBookWord: 8_000) == nil)
    let rate = try #require(match.wordsPerSecond)
    #expect(abs(rate - 2.5) < 0.01)
  }

  @Test func numbersSpokenAsWordsMatchDigitsInTheBook() throws {
    var words = book.words
    words.replaceSubrange(4_050..<4_051, with: ["1,204"])
    let numeric = SyntheticBook(words: words)
    var spoken = Array(book.words[4_000..<4_110])
    spoken.replaceSubrange(50..<51, with: ["one", "thousand", "two", "hundred", "and", "four"])
    let match = try #require(
      BookTextMatcher.match(SyntheticBook.timed(spoken), in: numeric.text))
    #expect(abs(match.landing - (4_109 + 4)) <= 1)
  }

  /// The alignment asks the same word pairs again and again; its table answers each as
  /// `isSimilar` does, near misses, strangers and words the book never uses alike.
  @Test func theAlignmentsSimilarityTableAnswersAsIsSimilarDoes() {
    let text = book.text
    let lower = 2_000
    let upper = 2_150
    var tokens = Array(book.words[2_040..<2_100])
    tokens += tokens.map { String($0.dropLast()) + "x" }
    tokens += ["zzzz", "q", "", book.words[2_100]]
    var table = BookTextMatcher.SimilarityTable(tokens, in: text, from: lower, to: upper)

    for _ in 0..<2 {
      for (token, word) in tokens.enumerated() {
        for column in 0..<(upper - lower) {
          let spelling = text.spelling[Int(text.words[lower + column])]
          #expect(
            table.isSimilar(token: token, column: column)
              == BookTextMatcher.isSimilar(word, spelling))
        }
      }
    }
  }
}

extension SyntheticBook {
  init(words: [String], paragraphLength: Int = 60) {
    self.init(seed: 0, wordCount: 0, paragraphLength: paragraphLength)
    self.words = words
  }
}
