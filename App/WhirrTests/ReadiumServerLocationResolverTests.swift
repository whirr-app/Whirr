import Foundation
import ReaderCore
import ReadiumShared
import Testing

@testable import Whirr

/// The server-location resolver's matching and the open's choice.
/// Opening a real publication needs a fixture EPUB this target does not carry, so the package
/// read and the Content API walk are covered on device (EL.5).
@MainActor
@Suite struct ReadiumServerLocationResolverTests {
  private static let resource = Data(
    """
    <html xmlns="http://www.w3.org/1999/xhtml"><head/><body>
      <h1>Chapter Two</h1>
      <p>It was the&nbsp;first   line.</p>
      <p><span>Inside a span</span> and after it.</p>
      <p>Again.</p>
      <p>Again.</p>
    </body></html>
    """.utf8)

  private static func locator(_ selector: String, total: Double?, href: String = "ch2.xhtml")
    throws -> Locator
  {
    Locator(
      href: try #require(AnyURL(string: href)),
      mediaType: try #require(MediaType("application/xhtml+xml")),
      locations: .init(totalProgression: total, otherLocations: ["cssSelector": .string(selector)]))
  }

  private static func elements() throws -> [(text: String, locator: Locator)] {
    [
      ("Chapter Two", try locator("h1", total: 0.40)),
      ("It was the first line.", try locator("p1", total: 0.41)),
      ("Inside a span and after it.", try locator("p2", total: 0.42)),
      ("Again.", try locator("p3", total: 0.43)),
      ("Again.", try locator("p4", total: 0.44)),
    ]
  }

  private static func steps(_ numbers: Int...) -> [EPUBCFI.Step] {
    numbers.map { EPUBCFI.Step(index: $0) }
  }

  @Test func theElementWithTheSameTextIsTheMatch() throws {
    let match = ReadiumServerLocationResolver.match(
      Self.steps(4, 4), in: Self.resource, elements: try Self.elements())

    #expect(match?.locations.cssSelector == "p1")
  }

  @Test func aPathBelowABlockMatchesTheBlock() throws {
    let match = ReadiumServerLocationResolver.match(
      Self.steps(4, 6, 2), in: Self.resource, elements: try Self.elements())

    #expect(match?.locations.cssSelector == "p2")
  }

  @Test func repeatedTextIsAmbiguousAndMatchesNothing() throws {
    #expect(
      ReadiumServerLocationResolver.match(
        Self.steps(4, 8), in: Self.resource, elements: try Self.elements()) == nil)
  }

  @Test func aMissingElementMatchesNothing() throws {
    #expect(
      ReadiumServerLocationResolver.match(
        Self.steps(4, 40), in: Self.resource, elements: try Self.elements()) == nil)
  }

  @Test func aMidBlockPointIsPlacedByAQuoteFromItsFirstWord() throws {
    // epub.js's page start, inside the span and after it; the block's selector is kept.
    let inSpan = try #require(EPUBCFI(parsing: "epubcfi(/6/4!/4/6/2/1:7)"))
    let afterSpan = try #require(EPUBCFI(parsing: "epubcfi(/6/4!/4/6/1:5)"))

    let first = ReadiumServerLocationResolver.place(inSpan, in: Self.resource, elements: try Self.elements())
    let second = ReadiumServerLocationResolver.place(
      afterSpan, in: Self.resource, elements: try Self.elements())

    #expect(first?.locations.cssSelector == "p2")
    #expect(first?.text.highlight == "a span and after it.")
    #expect(first?.text.before == "Inside ")
    #expect(second?.text.highlight == "after it.")
    #expect(second?.text.before == "Inside a span and ")
  }

  @Test func aBlockOrBlockStartPointIsPlacedByTheBlock() throws {
    for cfi in ["epubcfi(/6/4!/4/6)", "epubcfi(/6/4!/4/6/2/1:0)"] {
      let parsed = try #require(EPUBCFI(parsing: cfi))

      let placed = ReadiumServerLocationResolver.place(parsed, in: Self.resource, elements: try Self.elements())

      #expect(placed?.locations.cssSelector == "p2")
      #expect(placed?.text.highlight == nil)
    }
  }

  @Test func theSpanRunsFromTheFirstElementToTheLast() throws {
    #expect(abs(ReadiumServerLocationResolver.resourceSpan(try Self.elements()) - 0.04) < 1e-9)
    #expect(ReadiumServerLocationResolver.resourceSpan([]) == 0)
  }

  @Test func aResolvedServerLocationOpensThereElseItsFraction() throws {
    let server = try Self.locator("p1", total: 0.41)
    let progression = try Self.locator("p3", total: 0.43)
    let location = EPUBInitialLocation.serverLocation(cfi: "epubcfi(/6/4!/4/4)", totalProgression: 0.43)

    let resolved = ReadiumEPUBRenderer.resolveInitialLocation(
      for: location, positions: nil, progressionLocator: progression, serverLocator: server)
    let fallback = ReadiumEPUBRenderer.resolveInitialLocation(
      for: location, positions: nil, progressionLocator: progression, serverLocator: nil)
    let none = ReadiumEPUBRenderer.resolveInitialLocation(
      for: location, positions: nil, progressionLocator: nil, serverLocator: nil)

    #expect(resolved.target == "server-location")
    #expect(resolved.locator?.locations.cssSelector == "p1")
    #expect(fallback.target == "progression")
    #expect(none.target == "fallback")
  }

  @Test func theListenOfferFindsTheWalkedElementBySelectorAndResource() throws {
    let walked = (
      elements: [BookTextElement](),
      locators: [
        "t0": try Self.locator("p1", total: 0.41, href: "ch1.xhtml"),
        "t1": try Self.locator("p1", total: 0.41),
      ],
      order: ["t0", "t1"]
    )

    #expect(
      ReadiumBookTextExtractor.walkedElementID(
        of: try Self.locator("p1", total: 0.41), walked: walked) == "t1")
    #expect(
      ReadiumBookTextExtractor.walkedElementID(
        of: try Self.locator("p9", total: 0.41), walked: walked) == nil)
  }
}
