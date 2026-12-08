import ReaderCore
import Testing

@testable import AppModel

@Suite struct BookSentencesTests {
  typealias F = ReadAlongFixtures

  /// Elements of 6, 4 and 5 words: book words 0-5, 6-9, 10-14.
  let text = F.book([6, 4, 5])

  @Test func agreeingSentencesTargetTheirFirstAndLastWords() {
    var sentences = BookSentences()
    sentences.add(
      elementID: "e0",
      sentences: [F.sentence("e0.s0", "One two three."), F.sentence("e0.s1", "Four five six.")],
      in: text)
    #expect(sentences.agreeingElementCount == 1)
    #expect(sentences.target(ofWord: 0, in: text) == "e0.s0")
    #expect(sentences.target(ofWord: 2, in: text) == "e0.s0")
    #expect(sentences.target(ofWord: 3, in: text) == "e0.s1")
    #expect(sentences.target(ofWord: 5, in: text) == "e0.s1")
  }

  @Test func progressIsTheShareOfTheSentenceAlreadySpoken() {
    var sentences = BookSentences()
    sentences.add(
      elementID: "e0",
      sentences: [F.sentence("e0.s0", "One two three."), F.sentence("e0.s1", "Four five six.")],
      in: text)
    #expect(sentences.progress(ofWord: 0, in: text) == 0)
    #expect(sentences.progress(ofWord: 4, in: text) == 1.0 / 3)
    #expect(sentences.progress(ofWord: 5, in: text) == 2.0 / 3)
  }

  @Test func aFallbackElementsProgressRunsAcrossTheWholeElement() {
    var sentences = BookSentences()
    sentences.add(elementID: "e1", sentences: [F.sentence("e1.s0", "Only three words")], in: text)
    #expect(sentences.progress(ofWord: 6, in: text) == 0)
    #expect(sentences.progress(ofWord: 8, in: text) == 0.5)
    #expect(sentences.progress(ofWord: 12, in: text) == nil)
  }

  @Test func disagreeingCountsFallBackToTheElement() {
    var sentences = BookSentences()
    sentences.add(elementID: "e1", sentences: [F.sentence("e1.s0", "Only three words")], in: text)
    #expect(sentences.fallbackElementCount == 1)
    #expect(sentences.agreeingElementCount == 0)
    #expect(sentences.target(ofWord: 6, in: text) == "e1")
    #expect(sentences.target(ofWord: 9, in: text) == "e1")
  }

  @Test func noSentencesOrUnknownElementFallBack() {
    var sentences = BookSentences()
    sentences.add(elementID: "e2", sentences: [], in: text)
    sentences.add(elementID: "missing", sentences: [F.sentence("m.s0", "a b")], in: text)
    #expect(sentences.fallbackElementCount == 2)
    #expect(sentences.contains(elementID: "missing"))
    #expect(sentences.target(ofWord: 12, in: text) == "e2")
  }

  @Test func emptySentencesTakeNoWords() {
    var sentences = BookSentences()
    sentences.add(
      elementID: "e1",
      sentences: [
        F.sentence("e1.s0", "One two."), F.sentence("e1.s1", " — "), F.sentence("e1.s2", "Three four."),
      ], in: text)
    #expect(sentences.agreeingElementCount == 1)
    #expect(sentences.target(ofWord: 7, in: text) == "e1.s0")
    #expect(sentences.target(ofWord: 8, in: text) == "e1.s2")
  }

  @Test func countsCompareInNormalisedWords() {
    // "1984" is several spoken words and "well-known" is two, so raw token counts would not do.
    let year = BookTextNormaliser.words("1984").count
    #expect(year > 1)
    let book = BookText(elements: [
      BookTextElement(id: "n", text: "In 1984 a well-known man", href: "c.xhtml")
    ])
    #expect(book.wordCount == 1 + year + 1 + 2 + 1)
    var sentences = BookSentences()
    sentences.add(
      elementID: "n",
      sentences: [F.sentence("n.s0", "In 1984"), F.sentence("n.s1", "a well-known man")], in: book)
    #expect(sentences.agreeingElementCount == 1)
    #expect(sentences.target(ofWord: year, in: book) == "n.s0")
    #expect(sentences.target(ofWord: year + 1, in: book) == "n.s1")
    #expect(sentences.target(ofWord: book.wordCount - 1, in: book) == "n.s1")
    var wrong = BookSentences()
    wrong.add(elementID: "n", sentences: [F.sentence("n.s0", "In 1984")], in: book)
    #expect(wrong.fallbackElementCount == 1)
  }

  @Test func wordInAnElementNotAddedHasNoTarget() {
    var sentences = BookSentences()
    sentences.add(elementID: "e0", sentences: [], in: text)
    #expect(sentences.target(ofWord: 7, in: text) == nil)
    #expect(sentences.target(ofWord: -1, in: text) == nil)
    #expect(sentences.target(ofWord: 15, in: text) == nil)
    #expect(sentences.contains(elementID: "e1") == false)
  }

  @Test func addingAgainReplacesTheElement() {
    var sentences = BookSentences()
    sentences.add(elementID: "e1", sentences: [], in: text)
    sentences.add(
      elementID: "e1", sentences: [F.sentence("e1.s0", "a b c d")], in: text)
    #expect(sentences.agreeingElementCount == 1)
    #expect(sentences.fallbackElementCount == 0)
    #expect(sentences.target(ofWord: 8, in: text) == "e1.s0")
  }
}
