import Foundation

/// One run of the open publication's text, as the renderer reads it: in practice a paragraph,
/// since a reflowable EPUB's content iterator ends an element at each block boundary or line break.
///
/// The text is user content. It is held in memory for the reader session only and never written,
/// logged or sent (SECURITY.md rule 20).
public struct BookTextElement: Sendable, Equatable {
  /// Opaque to Core: only the renderer that produced it can resolve it to a place.
  public let id: String
  public let text: String
  /// The resource the element belongs to, as `ReadingPosition.href` and `TOCEntry.href` name it.
  public let href: String
  /// How far through its resource the element starts, in `0...1`, when the renderer knows.
  public let progression: Double?

  public init(id: String, text: String, href: String, progression: Double? = nil) {
    self.id = id
    self.text = text
    self.href = href
    self.progression = progression
  }
}

/// A place in the publication's text: an element and, when known, a word within it.
public struct BookTextLocation: Sendable, Equatable {
  public let elementID: String
  /// The word within the element, counted in the matcher's normalised words; zero is its start.
  public let wordOffset: Int

  public init(elementID: String, wordOffset: Int = 0) {
    self.elementID = elementID
    self.wordOffset = wordOffset
  }
}
