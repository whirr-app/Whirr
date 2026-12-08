import Foundation
import ReaderCore
import Testing

@testable import Whirr

@Suite struct ReadAlongSentenceTableTests {
  private func segments(_ texts: [String]) -> [(text: String, locator: Int)] {
    texts.enumerated().map { (text: $1, locator: $0) }
  }

  @Test func idsAreElementIDThenDenseKeptIndex() {
    let entries = ReadAlongSentenceTable.entries(
      element: "t7", segments: segments(["One. ", "Two.", "Three."]))

    #expect(entries.map { $0.sentence.id } == ["t7.s0", "t7.s1", "t7.s2"])
    #expect(entries.map { $0.sentence.text } == ["One.", "Two.", "Three."])
    #expect(entries.map { $0.locator } == [0, 1, 2])
  }

  @Test func letterlessSentencesAreDroppedAndIDsStayDense() {
    let entries = ReadAlongSentenceTable.entries(
      element: "t1", segments: segments(["First.", "...", " \u{201C} ", "R2D2 spoke.", "—"]))

    #expect(entries.map { $0.sentence.id } == ["t1.s0", "t1.s1"])
    #expect(entries.map { $0.locator } == [0, 3])
  }

  @Test func digitsCountAsReadable() {
    #expect(ReadAlongSentenceTable.isReadable("1984"))
    #expect(ReadAlongSentenceTable.isReadable("Hi"))
    #expect(ReadAlongSentenceTable.isReadable("... !") == false)
    #expect(ReadAlongSentenceTable.isReadable("") == false)
  }

  @Test func anElementWithNoSegmentsHasNoSentences() {
    #expect(ReadAlongSentenceTable.entries(element: "t0", segments: segments([])).isEmpty)
  }
}

@Suite struct ReadAlongTargetsTests {
  @Test func aSentenceIDResolvesFromTheSentenceStore() {
    let found = ReadAlongTargets.resolve(
      "t3.s1", sentences: ["t3.s1": "sentence"], elements: ["t3": "element"])
    #expect(found == "sentence")
  }

  @Test func anElementIDFallsBackToTheParagraph() {
    let found = ReadAlongTargets.resolve(
      "t3", sentences: ["t3.s1": "sentence"], elements: ["t3": "element"])
    #expect(found == "element")
  }

  @Test func anUnknownIDResolvesToNothing() {
    let found = ReadAlongTargets.resolve(
      "t9.s0", sentences: ["t3.s1": "sentence"], elements: ["t3": "element"])
    #expect(found == nil)
  }

  @Test func onlyAChangeOfResourceNeedsTheGroupCleared() {
    #expect(ReadAlongTargets.needsClear(previousHref: nil, newHref: "a.xhtml") == false)
    #expect(ReadAlongTargets.needsClear(previousHref: "a.xhtml", newHref: "a.xhtml") == false)
    #expect(ReadAlongTargets.needsClear(previousHref: "a.xhtml", newHref: "b.xhtml"))
  }
}

@Suite struct ReadAlongMoveBracketTests {
  private let start = Date(timeIntervalSinceReferenceDate: 1_000)

  @Test func aFreshBracketIsClosed() {
    #expect(ReadAlongMoveBracket().isOpen(at: start) == false)
  }

  @Test func anOpenBracketAbsorbsForAsLongAsItIsOpen() {
    var bracket = ReadAlongMoveBracket()
    bracket.open()
    #expect(bracket.isOpen(at: start.addingTimeInterval(60)))
  }

  @Test func aClosedBracketKeepsAbsorbingForItsGrace() {
    var bracket = ReadAlongMoveBracket()
    bracket.open()
    bracket.close(at: start, grace: 0.5)

    #expect(bracket.isOpen(at: start.addingTimeInterval(0.4)))
    #expect(bracket.isOpen(at: start.addingTimeInterval(0.5)) == false)
  }

  @Test func nestedBracketsStayOpenUntilTheLastCloses() {
    var bracket = ReadAlongMoveBracket()
    bracket.open()
    bracket.open()
    bracket.close(at: start, grace: 0.5)

    #expect(bracket.isOpen(at: start.addingTimeInterval(10)))

    bracket.close(at: start.addingTimeInterval(10), grace: 0.5)
    #expect(bracket.isOpen(at: start.addingTimeInterval(10.4)))
    #expect(bracket.isOpen(at: start.addingTimeInterval(10.6)) == false)
  }

  @Test func theLongestGraceWins() {
    var bracket = ReadAlongMoveBracket()
    bracket.open()
    bracket.close(at: start, grace: 1.0)
    bracket.open()
    bracket.close(at: start.addingTimeInterval(0.1), grace: 0.5)

    #expect(bracket.isOpen(at: start.addingTimeInterval(0.9)))
    #expect(bracket.isOpen(at: start.addingTimeInterval(1.1)) == false)
  }

  @Test func aCloseWithoutAnOpenChangesNothing() {
    var bracket = ReadAlongMoveBracket()
    bracket.close(at: start, grace: 5)
    #expect(bracket.isOpen(at: start) == false)
  }

  @Test func resetForgetsEverything() {
    var bracket = ReadAlongMoveBracket()
    bracket.open()
    bracket.reset()
    #expect(bracket.isOpen(at: start) == false)
  }
}

@Suite struct ReadAlongOnScreenScriptTests {
  @Test func scriptResultsParse() {
    #expect(ReadAlongOnScreenScript.outcome(fromScriptResult: "visible") == .visible)
    #expect(ReadAlongOnScreenScript.outcome(fromScriptResult: "hidden") == .hidden)
    #expect(ReadAlongOnScreenScript.outcome(fromScriptResult: "none") == .notDrawn)
  }

  @Test func aTargetRunningOnCarriesTheShareShown() {
    #expect(ReadAlongOnScreenScript.outcome(fromScriptResult: "runs:0.25") == .runsOn(shown: 0.25))
    #expect(ReadAlongOnScreenScript.outcome(fromScriptResult: "runs:1.5") == .runsOn(shown: 1))
    #expect(ReadAlongOnScreenScript.outcome(fromScriptResult: "runs:nope") == nil)
  }

  @Test func anythingElseCannotBeTold() {
    #expect(ReadAlongOnScreenScript.outcome(fromScriptResult: "maybe") == nil)
    #expect(ReadAlongOnScreenScript.outcome(fromScriptResult: 1) == nil)
    #expect(ReadAlongOnScreenScript.outcome(fromScriptResult: NSNull()) == nil)
  }

  @Test func theScriptReadsTheReadAlongGroup() {
    #expect(ReadAlongOnScreenScript.source(decorationID: "x").contains("getDecorations(\"readalong\")"))
  }

  /// Readium draws a decoration on a task, so the page can still hold the previous target's
  /// highlight when the check runs. The script measures only the decoration it was asked about.
  @Test func theScriptMeasuresOnlyTheTargetsOwnDecoration() {
    let source = ReadAlongOnScreenScript.source(decorationID: "readalong-ch1.p4.s2")
    #expect(source.contains("decoration.id !== \"readalong-ch1.p4.s2\""))
  }

  @Test func theDecorationIDIsQuotedForTheScript() {
    let source = ReadAlongOnScreenScript.source(decorationID: "a\"b\\c")
    #expect(source.contains("\"a\\\"b\\\\c\""))
  }

  @Test func eachTargetGetsItsOwnDecorationID() {
    #expect(ReadAlongOnScreenScript.decorationID(for: "ch1.p4.s2") == "readalong-ch1.p4.s2")
    #expect(
      ReadAlongOnScreenScript.decorationID(for: "ch1.p4.s2")
        != ReadAlongOnScreenScript.decorationID(for: "ch1.p4.s3"))
  }
}
