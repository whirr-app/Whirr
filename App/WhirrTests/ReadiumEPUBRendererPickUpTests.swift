import Foundation
import ReadiumShared
import Testing

@testable import Whirr

/// Finding the text element of the first block on screen, for Listen from here. Readium's
/// on-screen locator names its block with a short selector from the page's script, while the
/// Content API names elements by their full path from the root, so the two agree only on an id.
@MainActor
@Suite struct ReadiumEPUBRendererPickUpTests {
  private let chapter = "OEBPS/chapter3.xhtml"

  private var elements: [(id: String, locator: Locator)] {
    get throws {
      try [
        ("t10", locator(chapter, selector: "html > body > div.chapter > h1", text: "Chapter Three")),
        (
          "t11",
          locator(
            chapter, selector: "html > body > div.chapter > p:nth-child(2)",
            text: "The rain had not stopped for three days.")
        ),
        (
          "t12",
          locator(
            chapter, selector: "html > body > div.chapter > p:nth-child(3)",
            text: "Din walked the canal path alone.")
        ),
        ("t13", locator(chapter, selector: "html > body > div.chapter > p:nth-child(4)", text: "* * *")),
        ("t14", locator(chapter, selector: "html > body > div.chapter > p:nth-child(5)", text: "* * *")),
        ("t20", locator("OEBPS/chapter4.xhtml", selector: "#c4", text: "Chapter Four")),
      ]
    }
  }

  @Test func anOnScreenBlockWithoutAnIDIsFoundByItsText() throws {
    // The page script's selector for the same paragraph is the shortest unique one.
    let visible = try locator(
      chapter, selector: "div > p:nth-child(3)", text: "  Din walked the canal\n path alone. ")

    #expect(ReadiumEPUBRenderer.visibleElementID(of: visible, in: try elements) == "t12")
  }

  @Test func aMatchingSelectorWins() throws {
    let visible = try locator("OEBPS/chapter4.xhtml", selector: "#c4", text: "Something else")

    #expect(ReadiumEPUBRenderer.visibleElementID(of: visible, in: try elements) == "t20")
  }

  @Test func aBlockWhoseTextRepeatsIsNotGuessed() throws {
    let visible = try locator(chapter, selector: "p:nth-child(5)", text: "* * *")

    #expect(ReadiumEPUBRenderer.visibleElementID(of: visible, in: try elements) == nil)
  }

  /// Without a match the reader falls back to the page's own position, never to the chapter's
  /// first element, which is what an absent progression used to pick.
  @Test func anUnmatchedBlockIsNotTheChapterStart() throws {
    let visible = try locator(chapter, selector: "body", text: "Chapter Three The rain had not")

    #expect(ReadiumEPUBRenderer.visibleElementID(of: visible, in: try elements) == nil)
  }

  @Test func textInAnotherResourceIsNotMatched() throws {
    let visible = try locator(
      "OEBPS/chapter5.xhtml", selector: "p", text: "Din walked the canal path alone.")

    #expect(ReadiumEPUBRenderer.visibleElementID(of: visible, in: try elements) == nil)
  }

  private func locator(_ href: String, selector: String, text: String) throws -> Locator {
    Locator(
      href: try #require(AnyURL(string: href)),
      mediaType: try #require(MediaType("application/xhtml+xml")),
      locations: Locator.Locations(otherLocations: ["cssSelector": .string(selector)]),
      text: Locator.Text(highlight: text))
  }
}
