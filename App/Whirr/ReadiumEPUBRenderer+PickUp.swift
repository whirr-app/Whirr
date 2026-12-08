import Foundation
import ReaderCore
import ReadiumNavigator
import ReadiumShared

extension ReadiumEPUBRenderer {
  /// Bounds the walk over untrusted structure: a book with more elements is matched on its first
  /// this many, which is far beyond any novel.
  static let textElementLimit = 200_000

  /// The whole publication's text through Readium's Content API, one element per block. The
  /// locators stay in memory until the publication closes; the text is returned and never kept
  /// here (SECURITY.md rule 20).
  func textElements() async -> [BookTextElement] {
    guard lifecycle.state == .publicationOpen, let publication else { return [] }
    clearTextElements()
    let walked = await Self.walkTextElements(of: publication)
    // A publication change while walking invalidates what was read.
    guard self.publication === publication else { return [] }
    textElementLocators = walked.locators
    textElementOrder = walked.order
    return walked.elements
  }

  /// The text walk itself, shared with `ReadiumBookTextExtractor` so the reader and item detail
  /// index the same elements under the same ids.
  static func walkTextElements(
    of publication: Publication
  ) async -> (elements: [BookTextElement], locators: [String: Locator], order: [String]) {
    guard let content = publication.content(from: nil) else { return ([], [:], []) }
    let iterator = content.iterator()
    var elements: [BookTextElement] = []
    var locators: [String: Locator] = [:]
    var order: [String] = []
    while elements.count < textElementLimit, Task.isCancelled == false {
      guard let element = try? await iterator.next() else { break }
      guard let text = (element as? TextualContentElement)?.text,
        text.contains(where: { $0.isLetter || $0.isNumber })
      else { continue }
      let id = "t\(elements.count)"
      let locator = element.locator
      locators[id] = locator
      order.append(id)
      elements.append(
        BookTextElement(
          id: id, text: text, href: normalizedResourceHref(locator.href.string),
          progression: locator.locations.progression))
    }
    return (elements, locators, order)
  }

  /// The element holding the first visible block, or nil when it cannot be told, so the reader
  /// falls back to the page's position.
  func firstVisibleTextElement() async -> BookTextLocation? {
    guard textElementOrder.isEmpty == false, let navigator,
      let visible = await navigator.firstVisibleElementLocator()
    else { return nil }
    let elements = textElementOrder.compactMap { id in
      textElementLocators[id].map { (id: id, locator: $0) }
    }
    return Self.visibleElementID(of: visible, in: elements).map { BookTextLocation(elementID: $0) }
  }

  /// The element in `visible`'s resource that is the same block: by CSS selector, else by its
  /// text when exactly one element there has it. The page script names a block by its shortest
  /// unique selector and the Content API by its full path from the root, so selectors agree only
  /// on an id; the on-screen locator carries the block's text but no progression.
  static func visibleElementID(
    of visible: Locator, in elements: [(id: String, locator: Locator)]
  ) -> String? {
    let href = normalizedResourceHref(visible.href.string)
    let inResource = elements.filter { normalizedResourceHref($0.locator.href.string) == href }
    if let selector = visible.locations.cssSelector,
      let match = inResource.first(where: { $0.locator.locations.cssSelector == selector })
    {
      return match.id
    }
    guard let text = visible.text.highlight.map(collapsingWhitespace), text.isEmpty == false
    else { return nil }
    let matches = inResource.filter {
      $0.locator.text.highlight.map(collapsingWhitespace) == text
    }
    return matches.count == 1 ? matches[0].id : nil
  }

  private static func collapsingWhitespace(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  func go(toTextElement id: String) async throws {
    guard lifecycle.state == .publicationOpen, let navigator else {
      throw ReadiumEPUBRendererError.noPublication
    }
    guard let locator = textElementLocators[id] else {
      throw ReadiumEPUBRendererError.navigationFailed
    }
    openMoveBracket()
    defer { closeMoveBracket() }
    guard await navigator.go(to: locator, options: .none) else {
      throw ReadiumEPUBRendererError.navigationFailed
    }
  }

  func highlightTextElements(ids: [String]) async {
    guard let navigator, navigator.supports(decorationStyle: .highlight) else { return }
    let decorations = ids.compactMap { id in
      textElementLocators[id].map {
        Decoration(id: "pickup-\(id)", locator: $0, style: .highlight(tint: nil, isActive: false))
      }
    }
    navigator.apply(decorations: decorations, in: "pickup")
  }

  func clearTextElements() {
    textElementLocators.removeAll()
    textElementOrder.removeAll()
    clearReadAlong()
    guard let navigator, navigator.supports(decorationStyle: .highlight) else { return }
    navigator.apply(decorations: [], in: "pickup")
  }
}
