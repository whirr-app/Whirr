import Foundation

/// The first block on screen when a reading position was saved, so Listen from here can start the
/// audio at that page without the reader open.
///
/// The selector is publication structure (an `#id`, or a path of tags and `nth-child`), never the
/// block's text. It is device-only: kept beside the position, never uploaded, synced or exported.
/// The CFI is structure too (element indexes, no ids or text); it alone leaves the device, as the
/// position's `ebookLocation`, and is never logged.
public struct ReadingAnchor: Codable, Equatable, Sendable {
  /// The position this anchor was taken with. An anchor is used only while it still equals the
  /// saved position, so one left behind by a later write is ignored rather than trusted.
  public let position: ReadingPosition
  public let href: String
  public let cssSelector: String
  /// The block's round-tripped, epub.js-safe CFI; nil when the page or the round trip refused it.
  public let cfi: String?

  /// Nil when either string exceeds the shared bound: a selector is publication-controlled and
  /// unbounded until here. A CFI past its own outbound bound, or not a CFI, is dropped.
  public init?(position: ReadingPosition, href: String, cssSelector: String, cfi: String? = nil) {
    guard href.utf8.count <= ReadingPosition.maximumStringBytes,
      cssSelector.utf8.count <= ReadingPosition.maximumStringBytes, cssSelector.isEmpty == false
    else { return nil }
    self.position = position
    self.href = href
    self.cssSelector = cssSelector
    self.cfi = cfi.flatMap { $0.utf8.count <= EPUBCFI.maximumOutboundBytes ? validatedEPUBCFI($0) : nil }
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let position = try container.decode(ReadingPosition.self, forKey: .position)
    let href = try container.decode(String.self, forKey: .href)
    let cssSelector = try container.decode(String.self, forKey: .cssSelector)
    // Absent from anchors stored before the CFI existed.
    let cfi = try container.decodeIfPresent(String.self, forKey: .cfi)
    guard
      let anchor = ReadingAnchor(position: position, href: href, cssSelector: cssSelector, cfi: cfi)
    else {
      throw DecodingError.dataCorruptedError(
        forKey: .cssSelector, in: container, debugDescription: "Reading anchor out of bounds")
    }
    self = anchor
  }

  private enum CodingKeys: String, CodingKey {
    case position, href, cssSelector, cfi
  }
}
