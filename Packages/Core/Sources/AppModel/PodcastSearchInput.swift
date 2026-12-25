import Foundation

/// Classify before dispatch. Even an unsupported or malformed link must stay out of a
/// directory request. Never persist the input, which may contain private feed credentials.
public enum PodcastSearchInput: Equatable, Sendable {
  case empty
  case term(String)
  case link(String)
  case invalidLink

  public init(_ input: String) {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else {
      self = .empty
      return
    }
    if let separator = text.range(of: "://") {
      let scheme = text[..<separator.lowerBound].lowercased()
      let suffix = text[separator.upperBound...]
      guard !text.contains(where: { $0.isWhitespace }),
        ["https", "http", "feed", "itpc", "pcast"].contains(scheme),
        !suffix.contains("://"), !suffix.hasPrefix("/")
      else {
        self = .invalidLink
        return
      }
      let address = (scheme == "http" ? "http://" : "https://") + suffix
      guard let parts = URLComponents(string: address), parts.host?.isEmpty == false else {
        self = .invalidLink
        return
      }
      self = .link(address)
      return
    }
    // Also catch scheme-less addresses and broken podcast links, matching only address shapes
    // so titles such as "S1:E2", "Hidden Brain 2.0?" or "Pod@Night" stay searchable: a known
    // scheme and colon, a host with an alphabetic last label followed by a path, query or
    // fragment, a `www.` host, or an email-style address.
    let addressShapes = [
      #"\b(?:https?|feed|itpc|pcast|podcasts?|ftp|file|mailto|javascript|data|spotify):\S"#,
      #"(?<![\w.])[\w-]+(?:\.[\w-]+)*\.[a-z][a-z0-9-]+[/?#]\S"#,
      #"\bwww\.[\w-]"#,
      #"[^\s@]+@[\w-]+(?:\.[\w-]+)*\.[a-z]{2,}\b"#,
    ]
    if text.contains("//")
      || addressShapes.contains(where: {
        text.range(of: "(?i)" + $0, options: .regularExpression) != nil
      })
    {
      self = .invalidLink
    } else {
      self = .term(text)
    }
  }
}
