import Foundation
import Testing

@testable import ReaderCore

@Suite struct XHTMLNamedEntitiesTests {

  @Test func numericAndPredefinedReferencesPassThroughByteForByte() {
    let input = Data("<p>&#x41; &#65; &amp; &lt; &gt; &quot; &apos; &</p>".utf8)

    #expect(XHTMLNamedEntities.numeric(input) == input)
  }

  @Test func namedReferencesBecomeNumericOnes() {
    let output = XHTMLNamedEntities.numeric(Data("a&nbsp;b&hellip;c&madeup;d".utf8))

    #expect(String(decoding: output, as: UTF8.self) == "a&#160;b&#8230;c&#65533;d")
  }

  @Test func aNameLongerThanTheBoundIsLeftAlone() {
    let longName = String(repeating: "a", count: XHTMLNamedEntities.maximumNameLength + 1)
    let atBound = String(repeating: "a", count: XHTMLNamedEntities.maximumNameLength)
    let input = Data("&\(longName);".utf8)

    #expect(XHTMLNamedEntities.numeric(input) == input)
    #expect(
      String(decoding: XHTMLNamedEntities.numeric(Data("&\(atBound);".utf8)), as: UTF8.self)
        == "&#65533;")
  }

  @Test func dataWithoutAnAmpersandIsReturnedUnchanged() {
    let input = Data("<p>plain</p>".utf8)

    #expect(XHTMLNamedEntities.numeric(input) == input)
  }
}
