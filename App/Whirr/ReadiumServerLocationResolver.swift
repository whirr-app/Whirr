import Foundation
import ReaderCore
import ReadiumShared

/// Resolves another client's `ebookLocation` CFI to the Content API element it names,
/// for the reader's open and restore and for the listen offer.
///
/// The spine comes from the package itself (`EPUBPackageSpine`), never from `readingOrder`, which
/// drops non-linear itemrefs and so numbers them differently. The CFI's element is walked in the
/// resource's XML (`XHTMLElementPath`) and matched by text against the Content API's elements of
/// that resource only; a Content API seek alone is not trusted, since a selector it cannot place
/// silently starts at the resource's first element. The element's text is held for this one
/// resolution and never kept, logged or traced (SECURITY.md rule 20).
enum ReadiumServerLocationResolver {
  enum Outcome {
    /// The element's locator, carrying its text, so the navigator places it by text quote.
    case resolved(Locator)
    /// Not parsable, not in the reading order, or no single element with its text.
    case unresolved
    /// Resolved, but too far from the row's fraction to be the same reading.
    case stale
  }

  /// Bounds what one resolution reads from an untrusted archive.
  static let maximumPackageBytes = 4 * 1024 * 1024
  static let maximumResourceBytes = 16 * 1024 * 1024

  static func resolve(_ cfi: String, in publication: Publication, fraction: Double?) async
    -> Outcome
  {
    guard let parsed = EPUBCFI(parsing: cfi),
      let spine = await packageSpine(of: publication),
      spine.itemrefs.indices.contains(parsed.spineIndex),
      let itemHref = spine.itemrefs[parsed.spineIndex].href
    else { return .unresolved }
    let href = ReadiumEPUBRenderer.normalizedResourceHref(itemHref)
    guard
      let link = publication.readingOrder.first(where: {
        ReadiumEPUBRenderer.normalizedResourceHref($0.href) == href
      }),
      let bytes = await read(publication.get(link), limit: maximumResourceBytes),
      let start = await publication.locate(link)
    else { return .unresolved }

    let elements = await elements(of: publication, from: start, href: href)
    guard let match = place(parsed, in: bytes, elements: elements) else { return .unresolved }
    let span = resourceSpan(elements)
    guard let resolved = match.locations.totalProgression else {
      return fraction == nil ? .resolved(match) : .unresolved
    }
    return ServerLocationFreshness.accepts(resolved: resolved, resourceSpan: span, fraction: fraction)
      ? .resolved(match) : .stale
  }

  /// The element whose text is the CFI element's, exactly one in the resource. A CFI may end
  /// below a block (`<p><span>…`, where epub.js puts a page's first text node), so each
  /// shorter path is tried in turn down to `<body>`'s child.
  static func match(
    _ steps: [EPUBCFI.Step], in bytes: Data, elements: [(text: String, locator: Locator)]
  ) -> Locator? {
    matchedElement(steps, in: bytes, elements: elements)?.locator
  }

  /// The CFI's element, quoted from the CFI's text point when that is inside it, so the
  /// navigator lands on epub.js's first word, not a page earlier at the block's start; the
  /// block's own locator (and so its progression and selector) is kept.
  static func place(
    _ cfi: EPUBCFI, in bytes: Data, elements: [(text: String, locator: Locator)]
  ) -> Locator? {
    guard let matched = matchedElement(cfi.elementSteps, in: bytes, elements: elements) else {
      return nil
    }
    guard
      let preceding = XHTMLElementPath.text(in: bytes, before: cfi, within: matched.depth),
      let quote = EPUBTextQuote(blockText: matched.text, precedingText: preceding)
    else { return matched.locator }
    return matched.locator.copy(text: {
      $0 = Locator.Text(
        after: quote.after.isEmpty ? $0.after : quote.after, before: quote.before,
        highlight: quote.highlight)
    })
  }

  private static func matchedElement(
    _ steps: [EPUBCFI.Step], in bytes: Data, elements: [(text: String, locator: Locator)]
  ) -> (locator: Locator, text: String, depth: Int)? {
    var steps = steps
    while steps.count >= 2 {
      if let text = XHTMLElementPath.text(in: bytes, steps: steps).map(collapsingWhitespace),
        text.isEmpty == false
      {
        let matches = elements.filter { $0.text == text }
        if matches.count == 1 { return (matches[0].locator, text, steps.count) }
        if matches.count > 1 { return nil }
      }
      steps.removeLast()
    }
    return nil
  }

  /// The resource's share of the book, from its first element's total progression to its last.
  static func resourceSpan(_ elements: [(text: String, locator: Locator)]) -> Double {
    let progressions = elements.compactMap { $0.locator.locations.totalProgression }
    guard let first = progressions.first, let last = progressions.last else { return 0 }
    return max(0, last - first)
  }

  nonisolated static func collapsingWhitespace(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  /// The Content API's textual elements of one resource, with their text whitespace-collapsed.
  static func elements(
    of publication: Publication, from start: Locator, href: String
  ) async -> [(text: String, locator: Locator)] {
    guard let content = publication.content(from: start) else { return [] }
    let iterator = content.iterator()
    var elements: [(text: String, locator: Locator)] = []
    while elements.count < ReadiumEPUBRenderer.textElementLimit, Task.isCancelled == false {
      guard let element = try? await iterator.next(),
        ReadiumEPUBRenderer.normalizedResourceHref(element.locator.href.string) == href
      else { break }
      guard let text = (element as? TextualContentElement)?.text.map(collapsingWhitespace),
        text.isEmpty == false
      else { continue }
      elements.append((text, element.locator))
    }
    return elements
  }

  static func packageSpine(of publication: Publication) async -> EPUBPackageSpine? {
    guard let containerURL = AnyURL(string: "META-INF/container.xml"),
      let container = await read(publication.get(containerURL), limit: maximumPackageBytes),
      let packagePath = EPUBPackageSpine.packagePath(containerXML: container),
      let packageURL = AnyURL(string: packagePath) ?? AnyURL(legacyHREF: packagePath),
      let package = await read(publication.get(packageURL), limit: maximumPackageBytes)
    else { return nil }
    return EPUBPackageSpine(packageXML: package, packagePath: packagePath)
  }

  static func read(_ resource: (any Resource)?, limit: Int) async -> Data? {
    guard let resource, case .success(let data) = await resource.read(), data.count <= limit
    else { return nil }
    return data
  }
}
