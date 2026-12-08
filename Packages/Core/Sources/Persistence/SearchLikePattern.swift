import Foundation

/// `LIKE … ESCAPE '\'` patterns from user text, so `%`, `_` and `\` match themselves.
enum SearchLikePattern {
  static func escape(_ value: String) -> String {
    value
      .replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "%", with: "\\%")
      .replacingOccurrences(of: "_", with: "\\_")
  }

  /// A fragment found anywhere in the text.
  static func contains(_ fragment: String) -> String {
    "%\(escape(fragment))%"
  }

  /// The canonical fragments a query matches by, the same as `LibraryQuickFilter.fragments`
  /// (AppModel), which pins the two together in a test.
  static func fragments(_ query: String) -> [String] {
    SearchQueryNormalizer.canonicalize(query)
      .split(whereSeparator: \.isWhitespace)
      .map(String.init)
  }
}
