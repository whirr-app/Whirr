import Foundation
import ReaderCore
import ReadiumShared
import Testing

@testable import Whirr

/// The outbound CFI's shape and round trip. The page script runs
/// only in a loaded spread, so the script itself and the HTML re-parse are covered on device
/// (EL.5); these pin what Swift does with its result.
@MainActor
@Suite struct ReadiumOutboundCFITests {
  private static let resource = Data(
    """
    <html xmlns="http://www.w3.org/1999/xhtml"><head/><body>
      <h1>Chapter Two</h1>
      <p>It was the first line.</p>
      <p>Again.</p>
      <p>Again.</p>
    </body></html>
    """.utf8)

  private static let package = Data(
    """
    <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
      <metadata/>
      <manifest>
        <item id="c1" href="Text/ch1.xhtml" media-type="application/xhtml+xml"/>
        <item id="c2" href="Text/ch2.xhtml" media-type="application/xhtml+xml"/>
      </manifest>
      <spine><itemref idref="c1" linear="no"/><itemref idref="c2"/></spine>
    </package>
    """.utf8)

  private static func spine() throws -> EPUBPackageSpine {
    try #require(EPUBPackageSpine(packageXML: package, packagePath: "OEBPS/content.opf"))
  }

  private static func element(_ text: String, _ selector: String) throws -> (
    text: String, locator: Locator
  ) {
    (
      text,
      Locator(
        href: try #require(AnyURL(string: "OEBPS/Text/ch2.xhtml")), mediaType: .xhtml,
        locations: .init(otherLocations: ["cssSelector": .string(selector)]),
        text: .init(highlight: text))
    )
  }

  private static func elements() throws -> [(text: String, locator: Locator)] {
    [
      try element("Chapter Two", "html > body > h1"),
      try element("It was the first line.", "html > body > p:nth-child(2)"),
      try element("Again.", "html > body > p:nth-child(3)"),
      try element("Again.", "html > body > p:nth-child(4)"),
    ]
  }

  private static func block(_ text: String, steps: [Int]?, selector: String = "p:nth-child(2)")
    -> ReadiumOutboundCFI.PageBlock
  {
    .init(
      selector: selector, documentURL: "readium://publication/OEBPS/Text/ch2.xhtml", text: text,
      steps: steps)
  }

  private static func cfi(_ block: ReadiumOutboundCFI.PageBlock) throws -> String? {
    ReadiumOutboundCFI.cfi(
      for: block, href: "OEBPS/Text/ch2.xhtml", spine: try spine(), bytes: resource,
      elements: try elements())
  }

  @Test func aRoundTrippedBlockGetsAnIndexOnlyCFICountingNonLinearItemrefs() throws {
    let cfi = try Self.cfi(Self.block("It was the first line.", steps: [4, 4]))

    #expect(cfi == "epubcfi(/6/4!/4/4)")
  }

  @Test func aPathThatResolvesToAnotherBlockIsRefused() throws {
    // The path names the heading, the screen shows the first paragraph.
    #expect(try Self.cfi(Self.block("It was the first line.", steps: [4, 2])) == nil)
  }

  @Test func aBlockWhoseTextIsNotUniqueIsRefused() throws {
    #expect(
      try Self.cfi(Self.block("Again.", steps: [4, 6], selector: "p:nth-child(3)")) == nil)
  }

  @Test func aPathTheHTMLParseRefusedOrABodyOnlyPathSendsNoCFI() throws {
    #expect(try Self.cfi(Self.block("It was the first line.", steps: nil)) == nil)
    #expect(try Self.cfi(Self.block("It was the first line.", steps: [4])) == nil)
  }

  @Test func aResourceOutsideTheSpineSendsNoCFI() throws {
    let cfi = ReadiumOutboundCFI.cfi(
      for: Self.block("It was the first line.", steps: [4, 4]), href: "OEBPS/Text/notes.xhtml",
      spine: try Self.spine(), bytes: Self.resource, elements: try Self.elements())
    #expect(cfi == nil)
  }

  @Test func theScriptResultDecodesAndADocumentMustBeThePositionsResource() throws {
    let json = ##"{"selector":"#p4","url":"readium://pub/OEBPS/Text/ch2.xhtml","text":"x","steps":[4,8]}"##
    let block = try #require(ReadiumOutboundCFI.pageBlock(fromScriptResult: json))
    #expect(block.steps == [4, 8])
    #expect(block.selector == "#p4")
    let refused = #"{"selector":"body","url":"readium://pub/a.xhtml","text":"","steps":null}"#
    #expect(try #require(ReadiumOutboundCFI.pageBlock(fromScriptResult: refused)).steps == nil)
    #expect(ReadiumOutboundCFI.pageBlock(fromScriptResult: 42) == nil)

    #expect(ReadiumOutboundCFI.document(block.documentURL, isResource: "OEBPS/Text/ch2.xhtml"))
    #expect(ReadiumOutboundCFI.document(block.documentURL, isResource: "OEBPS/Text/ch3.xhtml") == false)
    #expect(ReadiumOutboundCFI.document(block.documentURL, isResource: "h2.xhtml") == false)
  }
}
