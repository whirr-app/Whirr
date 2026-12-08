import Foundation
import ReaderCore
import ReadiumNavigator
import ReadiumShared

/// The reading anchor: the first block on screen, taken as each position
/// is reported so the tracker's later, debounced write never pairs a position with a later page.
/// It carries the block's outbound CFI when one round-trips.
extension ReadiumEPUBRenderer {
  func takeReadingAnchor(for position: ReadingPosition, href: String) {
    guard let navigator, let publication else { return }
    anchorRequestPosition = position
    pendingAnchorTask = Task { [weak self] in
      let result = await navigator.evaluateJavaScript(ReadiumOutboundCFI.pageScript)
      // The page reports the document it is showing; a block from another resource cannot
      // anchor this position.
      guard case .success(let value) = result,
        let block = ReadiumOutboundCFI.pageBlock(fromScriptResult: value),
        ReadiumOutboundCFI.document(block.documentURL, isResource: href)
      else { return }
      let cfi = await self?.outboundCFI(for: block, href: href, in: publication)
      // A later page's request supersedes this one, even if it finishes first.
      guard let self, anchorRequestPosition == position else { return }
      latestReadingAnchor = ReadingAnchor(
        position: position, href: href, cssSelector: block.selector, cfi: cfi)
    }
  }

  /// Waits for the anchor being taken, so a flush straight after a page turn can carry its CFI.
  /// The emitter bounds the wait.
  func readingAnchor(for position: ReadingPosition) async -> ReadingAnchor? {
    await pendingAnchorTask?.value
    guard let anchor = latestReadingAnchor, anchor.position == position else { return nil }
    return anchor
  }

  /// The spine is read once per open and the resource once per resource, so a page turn costs
  /// the script and one cached match.
  private func outboundCFI(
    for block: ReadiumOutboundCFI.PageBlock, href: String, in publication: Publication
  ) async -> String? {
    guard block.steps != nil else { return nil }
    if outboundCFICache == nil {
      guard let spine = await ReadiumServerLocationResolver.packageSpine(of: publication),
        publication === self.publication
      else { return nil }
      outboundCFICache = ReadiumOutboundCFI.Cache(spine: spine)
    }
    let normalized = Self.normalizedResourceHref(href)
    if outboundCFICache?.href != normalized {
      guard
        let link = publication.readingOrder.first(where: {
          Self.normalizedResourceHref($0.href) == normalized
        }),
        let bytes = await ReadiumServerLocationResolver.read(
          publication.get(link), limit: ReadiumServerLocationResolver.maximumResourceBytes),
        let start = await publication.locate(link)
      else { return nil }
      let elements = await ReadiumServerLocationResolver.elements(
        of: publication, from: start, href: normalized)
      guard publication === self.publication else { return nil }
      outboundCFICache?.href = normalized
      outboundCFICache?.bytes = bytes
      outboundCFICache?.elements = elements
    }
    guard let cache = outboundCFICache else { return nil }
    return ReadiumOutboundCFI.cfi(
      for: block, href: href, spine: cache.spine, bytes: cache.bytes, elements: cache.elements)
  }
}
