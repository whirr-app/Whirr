import Foundation

/// A contents entry that begins a resource, for Listen from here's first guess.
public struct EPUBTextChapter: Sendable, Equatable {
  public let title: String
  /// Normalised as `BookTextElement.href` is.
  public let href: String

  public init(title: String, href: String) {
    self.title = title
    self.href = href
  }
}

/// Where a whole-book fraction lands: the resource it falls in and the progression within it,
/// as the publication's own positions place it.
public struct EPUBLocatedProgression: Sendable, Equatable {
  /// Normalised as `BookTextElement.href` is.
  public let href: String
  /// Position-weighted, not the elements' index fraction, so it fixes the resource but only
  /// approximates the place within it.
  public let progression: Double

  public init(href: String, progression: Double) {
    self.href = href
    self.progression = progression
  }
}

/// The exact place a text read resolves to an element, besides the saved position's resource.
public enum EPUBTextPlace: Sendable, Equatable {
  /// This device's anchor, taken at the saved position.
  case anchor(ReadingAnchor)
  /// Another client's `ebookLocation` CFI.
  case serverLocation(String)
}

/// A downloaded book's text, read without the reader.
public struct EPUBTextContents: Sendable, Equatable {
  /// In reading order, one per block, as `EPUBRendering.textElements()` gives them.
  public let elements: [BookTextElement]
  public let chapters: [EPUBTextChapter]
  /// The href the caller passed, normalised as the elements' are; nil when none was passed.
  public let positionHref: String?
  /// The element the place names, when it resolved to one (an anchor's block, or a server CFI's
  /// element that passed the freshness check against the located fraction).
  public let anchorElementID: String?
  /// The fraction the caller passed, located; nil when none was passed or it located nothing.
  public let located: EPUBLocatedProgression?

  public init(
    elements: [BookTextElement], chapters: [EPUBTextChapter], positionHref: String?,
    anchorElementID: String?, located: EPUBLocatedProgression? = nil
  ) {
    self.elements = elements
    self.chapters = chapters
    self.positionHref = positionHref
    self.anchorElementID = anchorElementID
    self.located = located
  }
}

/// Reads an EPUB's text without rendering it, so Listen from here can run from item detail.
///
/// Separate from `EPUBRendering` for the reason `EPUBTableOfContentsReading` is: the production
/// adapter opens its own copy of the publication and can never close the reader's. The text is
/// book content: it is returned for one run, never kept, logged or persisted (SECURITY.md rule 20).
///
/// Failures reuse `EPUBRenderingOpenFailure`: a missing file is `.noEbook`, a restricted
/// publication `.drmProtected`, anything else `.unopenable`.
public protocol EPUBTextReading: Sendable {
  func textContents(
    localFileURL: URL, normalizing href: String?, place: EPUBTextPlace?,
    locating totalProgression: Double?
  ) async throws -> EPUBTextContents
}

/// Default conformance for compositions with no extractor. Always throws `noEbook`, so nothing is
/// offered.
public struct NoOpEPUBTextReading: EPUBTextReading, Sendable {
  public init() {}

  public func textContents(
    localFileURL: URL, normalizing href: String?, place: EPUBTextPlace?,
    locating totalProgression: Double?
  ) async throws -> EPUBTextContents {
    throw EPUBRenderingOpenFailure.noEbook
  }
}
