import Foundation

/// A text quote that starts partway into a block, so a server CFI that names a point inside a
/// block (epub.js's page start, `…/1:234`) lands on that word rather than the block's start, which
/// may be a page earlier. The navigator places it by text quote.
///
/// Each part is bounded, and like the block's own text it is held for one navigation and never
/// kept, logged or traced (SECURITY.md rule 14).
public struct EPUBTextQuote: Equatable, Sendable {
  /// Characters of quote and of context either side: enough to place it, short enough that the
  /// quote's box starts on the page that holds its first word.
  public static let contextLength = 64

  public let before: String
  public let highlight: String
  public let after: String

  public init(before: String, highlight: String, after: String) {
    self.before = before
    self.highlight = highlight
    self.after = after
  }

  /// `blockText` is the block's whitespace-collapsed text; `precedingText` the block's raw text
  /// before the point. Nil when the point is at the block's start or end, so the block itself
  /// places it, or when the two texts disagree.
  public init?(blockText: String, precedingText: String) {
    let preceding = precedingText.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    guard !preceding.isEmpty, blockText.hasPrefix(preceding) else { return nil }
    let rest = blockText.dropFirst(preceding.count).drop(while: \.isWhitespace)
    guard !rest.isEmpty else { return nil }
    let length = Self.contextLength
    self.init(
      before: String(blockText.dropLast(rest.count).suffix(length)),
      highlight: String(rest.prefix(length)),
      after: String(rest.dropFirst(length).prefix(length)))
  }
}
