import Foundation
import ReaderCore
import ReadiumShared

/// The CFI Whirr sends as `ebookLocation` for the block on screen:
/// built from the page's element path, kept only when an HTML parse reaches the same tags (what
/// epub.js's `srcdoc` iframe runs) and when §3.2's resolver maps it back to the on-screen block.
/// Structure only leaves the device; the block's text is held for the round trip and dropped.
enum ReadiumOutboundCFI {
  /// The first block on screen, as the page script reports it.
  struct PageBlock: Equatable {
    var selector: String
    var documentURL: String
    var text: String
    /// Even indices from the root element down, `<body>` first; nil when the page refused them.
    var steps: [Int]?
  }

  /// One open's spine and the last resource walked, so a page turn's round trip is one lookup.
  struct Cache {
    var spine: EPUBPackageSpine
    var href: String?
    var bytes = Data()
    var elements: [(text: String, locator: Locator)] = []
  }

  /// Readium's first visible block, its element path to the root and the document's URL, in one
  /// evaluation. The path is kept only when an HTML re-parse of the document (cached per page)
  /// reaches the same tag at every step; `body` itself has no path.
  static let pageScript = """
    (function () {
      var located = readium.findFirstVisibleLocator();
      var selector = located && located.locations && located.locations.cssSelector;
      var element = selector ? document.querySelector(selector) : null;
      if (!element) return null;
      var result = { selector: selector, url: document.URL, text: element.textContent || "", steps: null };
      if (element === document.body || element === document.documentElement) return JSON.stringify(result);
      var path = [];
      for (var node = element; node && node !== document.documentElement; node = node.parentElement) {
        var index = 0;
        for (var sibling = node.previousElementSibling; sibling; sibling = sibling.previousElementSibling) index++;
        path.unshift({ step: (index + 1) * 2, tag: node.localName });
      }
      var cache = window.__whirrHTMLParse;
      if (!cache || cache.url !== document.URL) {
        var html = new DOMParser().parseFromString(new XMLSerializer().serializeToString(document), "text/html");
        cache = window.__whirrHTMLParse = { url: document.URL, document: html };
      }
      var probe = cache.document.documentElement;
      for (var i = 0; i < path.length; i++) {
        probe = probe ? probe.children[path[i].step / 2 - 1] : null;
        if (!probe || probe.localName !== path[i].tag) return JSON.stringify(result);
      }
      result.steps = path.map(function (entry) { return entry.step; });
      return JSON.stringify(result);
    })()
    """

  static func pageBlock(fromScriptResult value: Any) -> PageBlock? {
    guard let json = value as? String,
      let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
      let selector = object["selector"] as? String, let url = object["url"] as? String
    else { return nil }
    let steps = (object["steps"] as? [NSNumber])?.map(\.intValue)
    return PageBlock(
      selector: selector, documentURL: url, text: object["text"] as? String ?? "", steps: steps)
  }

  /// Whether the page's document is `href`'s resource: a page turn between the position and the
  /// script would otherwise pair this position with the next resource's block.
  static func document(_ documentURL: String, isResource href: String) -> Bool {
    guard let path = URL(string: documentURL)?.path,
      let resource = ReadiumEPUBRenderer.normalizedResourceHref(href).removingPercentEncoding,
      resource.isEmpty == false
    else { return false }
    return path == "/" + resource || path.hasSuffix("/" + resource)
  }

  /// The block's CFI, or nil when any step refuses: no path, no itemref for the resource, a shape
  /// epub.js cannot take, or a round trip that lands on another block.
  static func cfi(
    for block: PageBlock, href: String, spine: EPUBPackageSpine, bytes: Data,
    elements: [(text: String, locator: Locator)]
  ) -> String? {
    let href = ReadiumEPUBRenderer.normalizedResourceHref(href)
    guard let steps = block.steps,
      let itemrefIndex = spine.itemrefs.firstIndex(where: {
        $0.href.map(ReadiumEPUBRenderer.normalizedResourceHref) == href
      }),
      let cfi = EPUBCFI.outbound(
        spineStep: spine.spineStep, itemrefIndex: itemrefIndex, elementSteps: steps),
      let parsed = EPUBCFI(parsing: cfi), parsed.spineIndex == itemrefIndex,
      let resolved = ReadiumServerLocationResolver.match(
        parsed.elementSteps, in: bytes, elements: elements),
      let onScreen = onScreenLocator(of: block, href: href, elements: elements),
      resolved.locations.cssSelector == onScreen.locations.cssSelector
    else { return nil }
    return cfi
  }

  /// The resource element that is the on-screen block, as `visibleElementID` maps it.
  static func onScreenLocator(
    of block: PageBlock, href: String, elements: [(text: String, locator: Locator)]
  ) -> Locator? {
    guard let url = AnyURL(string: href) ?? AnyURL(legacyHREF: href) else { return nil }
    let visible = Locator(
      href: url, mediaType: .xhtml,
      locations: .init(otherLocations: ["cssSelector": .string(block.selector)]),
      text: .init(highlight: block.text))
    let indexed = elements.enumerated().map { (id: String($0.offset), locator: $0.element.locator) }
    guard let id = ReadiumEPUBRenderer.visibleElementID(of: visible, in: indexed), let index = Int(id)
    else { return nil }
    return elements[index].locator
  }
}
