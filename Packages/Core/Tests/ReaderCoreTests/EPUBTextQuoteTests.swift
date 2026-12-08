import Testing

@testable import ReaderCore

/// The quote that lands a server CFI on epub.js's first word rather than its block's start.
@Suite struct EPUBTextQuoteTests {
  @Test func theQuoteStartsWhereThePrecedingTextEnds() throws {
    let quote = try #require(
      EPUBTextQuote(blockText: "Amet consectetur elit.", precedingText: "Amet consectetur el"))

    #expect(quote == EPUBTextQuote(before: "Amet consectetur el", highlight: "it.", after: ""))
  }

  @Test func rawWhitespaceInThePrecedingTextIsCollapsedAsTheBlocksIs() throws {
    let quote = try #require(
      EPUBTextQuote(blockText: "Amet consectetur elit.", precedingText: "Amet\n    cons"))

    #expect(quote.highlight == "ectetur elit.")
    #expect(quote.before == "Amet cons")
  }

  @Test func aPointAfterASpaceStartsAtTheNextWord() throws {
    let quote = try #require(
      EPUBTextQuote(blockText: "Amet consectetur elit.", precedingText: "Amet  "))

    #expect(quote.highlight == "consectetur elit.")
    #expect(quote.before == "Amet ")
  }

  @Test func theContextIsBounded() throws {
    let words = (0..<100).map { "w\($0)" }.joined(separator: " ")
    let preceding = (0..<50).map { "w\($0)" }.joined(separator: " ") + " "

    let quote = try #require(EPUBTextQuote(blockText: words, precedingText: preceding))

    #expect(quote.before.count == EPUBTextQuote.contextLength)
    #expect(quote.highlight.count == EPUBTextQuote.contextLength)
    #expect(quote.after.count == EPUBTextQuote.contextLength)
    #expect(quote.highlight.hasPrefix("w50 w51"))
    #expect(quote.before.hasSuffix("w49 "))
  }

  @Test func noQuoteAtTheBlocksStartOrEndOrForOtherText() {
    let block = "Amet consectetur elit."

    #expect(EPUBTextQuote(blockText: block, precedingText: "") == nil)
    #expect(EPUBTextQuote(blockText: block, precedingText: "  \n") == nil)
    #expect(EPUBTextQuote(blockText: block, precedingText: block) == nil)
    #expect(EPUBTextQuote(blockText: block, precedingText: "Lorem") == nil)
  }
}
