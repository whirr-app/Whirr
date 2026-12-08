import Foundation
import Testing

@testable import ReaderCore

@Suite struct XHTMLElementPathTests {

  private static let document = Data(
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <html xmlns="http://www.w3.org/1999/xhtml">
      <head><title>Lorem</title></head>
      <body id="body01">
        <h1>Dolor sit</h1>
        <!-- comments are not elements -->
        <p id="para05">Amet <em>consectetur</em> elit.</p>
        <div><p>Sed do <![CDATA[eiusmod]]> tempor.</p><p id="deep">Ut labore.</p></div>
      </body>
    </html>
    """.utf8)

  private static func steps(_ numbers: Int...) -> [EPUBCFI.Step] {
    numbers.map { EPUBCFI.Step(index: $0) }
  }

  @Test func walksElementChildrenOnly() {
    // head is step 2, body step 4; body's children: h1 (2), p (4), div (6).
    #expect(XHTMLElementPath.text(in: Self.document, steps: Self.steps(4, 2)) == "Dolor sit")
    #expect(
      XHTMLElementPath.text(in: Self.document, steps: Self.steps(4, 4)) == "Amet consectetur elit.")
  }

  @Test func includesCDATAAndNestedText() {
    #expect(
      XHTMLElementPath.text(in: Self.document, steps: Self.steps(4, 6, 2)) == "Sed do eiusmod tempor.")
  }

  @Test func targetsTheHeadAndNestedElements() {
    #expect(XHTMLElementPath.text(in: Self.document, steps: Self.steps(2, 2)) == "Lorem")
    #expect(XHTMLElementPath.text(in: Self.document, steps: Self.steps(4, 4, 2)) == "consectetur")
  }

  @Test func matchingIdAssertionsAgreeWithTheIndexPath() {
    let steps = [EPUBCFI.Step(index: 4, id: "body01"), EPUBCFI.Step(index: 4, id: "para05")]

    #expect(XHTMLElementPath.text(in: Self.document, steps: steps) == "Amet consectetur elit.")
  }

  @Test func idThatDisagreesWithItsIndexWins() {
    // Index 2 is the h1, but the asserted id belongs to the paragraph at index 4.
    let steps = [EPUBCFI.Step(index: 4), EPUBCFI.Step(index: 2, id: "para05")]

    #expect(XHTMLElementPath.text(in: Self.document, steps: steps) == "Amet consectetur elit.")
  }

  @Test func idWinsWhenTheIndexPathDoesNotExistAndLaterStepsWalkFromIt() {
    let steps = [
      EPUBCFI.Step(index: 4), EPUBCFI.Step(index: 90, id: "para05"), EPUBCFI.Step(index: 2),
    ]

    #expect(XHTMLElementPath.text(in: Self.document, steps: steps) == "consectetur")
  }

  @Test func unknownIdFallsBackToTheIndexPath() {
    let steps = [EPUBCFI.Step(index: 4), EPUBCFI.Step(index: 2, id: "missing")]

    #expect(XHTMLElementPath.text(in: Self.document, steps: steps) == "Dolor sit")
  }

  @Test func stepsBeyondTheChildrenYieldNil() {
    #expect(XHTMLElementPath.text(in: Self.document, steps: Self.steps(4, 20)) == nil)
    #expect(XHTMLElementPath.text(in: Self.document, steps: Self.steps(8)) == nil)
  }

  @Test func invalidStepsYieldNil() {
    #expect(XHTMLElementPath.text(in: Self.document, steps: []) == nil)
    #expect(XHTMLElementPath.text(in: Self.document, steps: Self.steps(4, 3)) == nil)
    #expect(XHTMLElementPath.text(in: Self.document, steps: Self.steps(4, 0)) == nil)
  }

  @Test func htmlNamedEntitiesDoNotStopTheWalk() {
    // XMLParser alone stops at &nbsp; without a DTD and drops it under an external DOCTYPE.
    let bare = Data("<html><head/><body><p>Lorem&nbsp;ipsum</p><p>Dolor</p></body></html>".utf8)
    let legacy = Data(
      """
      <?xml version="1.0"?>
      <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">
      <html><head/><body><p>Lorem&nbsp;ipsum&hellip;</p></body></html>
      """.utf8)

    #expect(XHTMLElementPath.text(in: bare, steps: Self.steps(4, 2)) == "Lorem\u{A0}ipsum")
    #expect(XHTMLElementPath.text(in: bare, steps: Self.steps(4, 4)) == "Dolor")
    #expect(XHTMLElementPath.text(in: legacy, steps: Self.steps(4, 2)) == "Lorem\u{A0}ipsum\u{2026}")
  }

  @Test func unknownNamedEntitiesBecomeAReplacementCharacter() {
    let unknown = Data("<html><head/><body><p>a&madeup;b</p></body></html>".utf8)
    let unterminated = Data("<html><head/><body><p>a &amp c</p></body></html>".utf8)
    let untouched = Data("<html><head/><body><p>&#160;&amp;</p></body></html>".utf8)

    #expect(XHTMLElementPath.text(in: unknown, steps: Self.steps(4, 2)) == "a\u{FFFD}b")
    #expect(XHTMLElementPath.text(in: unterminated, steps: Self.steps(4, 2)) == nil)
    #expect(XHTMLElementPath.text(in: untouched, steps: Self.steps(4, 2)) == "\u{A0}&")
  }

  @Test func theLatin1TableRunsFromNbspToYuml() {
    #expect(XHTMLNamedEntities.latin1.count == 96)
    #expect(XHTMLNamedEntities.codePoints["nbsp"] == 0xA0)
    #expect(XHTMLNamedEntities.codePoints["eacute"] == 0xE9)
    #expect(XHTMLNamedEntities.codePoints["yuml"] == 0xFF)
    #expect(XHTMLNamedEntities.codePoints["Yuml"] == 376)
  }

  @Test func predefinedAndNumericEntitiesResolve() {
    let data = Data("<html><head/><body><p>a &amp; b&#160;c &lt;d&gt;</p></body></html>".utf8)

    #expect(XHTMLElementPath.text(in: data, steps: Self.steps(4, 2)) == "a & b\u{A0}c <d>")
  }

  @Test func malformedDocumentsYieldNil() {
    #expect(XHTMLElementPath.text(in: Data("<html><body><p>x</body></html>".utf8), steps: Self.steps(4, 2)) == nil)
    #expect(XHTMLElementPath.text(in: Data(), steps: Self.steps(4)) == nil)
  }

  @Test func textIsBoundedWithoutSplittingACharacter() throws {
    let body = String(repeating: "\u{4E16}", count: XHTMLElementPath.maximumTextBytes)
    let data = Data("<html><head/><body><p>\(body)</p></body></html>".utf8)

    let text = try #require(XHTMLElementPath.text(in: data, steps: Self.steps(4, 2)))

    #expect(text.utf8.count <= XHTMLElementPath.maximumTextBytes)
    #expect(text.utf8.count > XHTMLElementPath.maximumTextBytes - 4)
    #expect(text.allSatisfy { $0 == "\u{4E16}" })
  }

  @Test func externalEntitiesAreNotResolved() {
    let data = Data(
      """
      <?xml version="1.0"?>
      <!DOCTYPE html [<!ENTITY secret SYSTEM "file:///etc/hosts">]>
      <html><head/><body><p>before &secret; after</p></body></html>
      """.utf8)

    let text = XHTMLElementPath.text(in: data, steps: Self.steps(4, 2))

    #expect(text?.contains("localhost") != true)
  }

  @Test func elementCountIsBounded() {
    let body = String(repeating: "<i/>", count: XHTMLElementPath.maximumElements)
    let data = Data("<html><head/><body>\(body)</body></html>".utf8)

    #expect(XHTMLElementPath.text(in: data, steps: Self.steps(4, 2)) == nil)
  }

  // MARK: The text before a CFI's text point (epub.js's page start)

  private static func point(_ cfi: String) throws -> EPUBCFI {
    try #require(EPUBCFI(parsing: cfi))
  }

  @Test func textBeforeAPointCountsTextNodesAndUTF16Offsets() throws {
    // The `<p>`'s text nodes are "Amet " (/1) and " elit." (/3), either side of `<em>`.
    #expect(
      XHTMLElementPath.text(in: Self.document, before: try Self.point("epubcfi(/6/4!/4/4/1:2)"), within: 2)
        == "Am")
    #expect(
      XHTMLElementPath.text(in: Self.document, before: try Self.point("epubcfi(/6/4!/4/4/3:3)"), within: 2)
        == "Amet consectetur el")
    let emoji = Data("<html><head/><body><p>\u{1F600} x</p></body></html>".utf8)
    #expect(
      XHTMLElementPath.text(in: emoji, before: try Self.point("epubcfi(/6/4!/4/2/1:2)"), within: 2)
        == "\u{1F600}")
  }

  @Test func textBeforeAPointBelowTheBlockIncludesTheBlocksEarlierText() throws {
    let point = try Self.point("epubcfi(/6/4!/4/4/2/1:4)")

    #expect(XHTMLElementPath.text(in: Self.document, before: point, within: 2) == "Amet cons")
    #expect(XHTMLElementPath.text(in: Self.document, before: point, within: 3) == "cons")
  }

  @Test func textBeforeAPointAtTheStartIsEmpty() throws {
    #expect(
      XHTMLElementPath.text(in: Self.document, before: try Self.point("epubcfi(/6/4!/4/2/1:0)"), within: 2)
        == "")
  }

  @Test func textBeforeAPointThatIsNotThereIsNil() throws {
    // Past the text node's end, a third text node the `<p>` lacks, no text step, depth outside
    // the path.
    for (cfi, depth) in [
      ("epubcfi(/6/4!/4/2/1:99)", 2), ("epubcfi(/6/4!/4/4/5:0)", 2), ("epubcfi(/6/4!/4/4)", 2),
      ("epubcfi(/6/4!/4/4/1:2)", 0), ("epubcfi(/6/4!/4/4/1:2)", 3),
    ] {
      #expect(XHTMLElementPath.text(in: Self.document, before: try Self.point(cfi), within: depth) == nil)
    }
  }
}
