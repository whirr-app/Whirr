import Foundation

/// The scheme a server address is reached over: the setup screen's protocol menu.
public enum ServerAddressScheme: String, Sendable, Equatable, CaseIterable {
  case http
  case https
}

/// A server address as the user typed or pasted it, reduced to the address Whirr will use.
///
/// Pasted browser addresses carry a web-client page, a query, a fragment or credentials, none of
/// which belong in a server base. This keeps the scheme, host, port and any path prefix up to the
/// first web-client page, so `http://nas:13378/audiobookshelf/library/abc?x=1` becomes
/// `http://nas:13378/audiobookshelf`. It only rewrites text: `ABSServerConfig` stays the strict
/// last check, and nothing is sent until the user continues.
public struct ServerAddressInput: Sendable, Equatable {
  /// The first path segment that is a page of ABS's web client (its `client/pages/` directory),
  /// or a server route people paste (`/feed/:slug`). Everything from it onward is dropped.
  /// `podcast` and `stats` pages nest under `library` and `config`, so they need no entry.
  static let webClientSegments: Set<String> = [
    "account", "audiobook", "author", "batch", "collection", "config", "feed", "item", "library",
    "login", "oops", "playlist", "share", "upload",
  ]

  public let url: URL
  public let scheme: ServerAddressScheme
  /// The address without its scheme, as the text field should show it: host, any port, and any
  /// path prefix.
  public let displayAddress: String

  /// Nil when nothing usable was typed: an empty field, an unsupported scheme, or text that is not
  /// a URL. A scheme in the text wins over `defaultScheme`, the menu's current value.
  public init?(text: String, defaultScheme: ServerAddressScheme) {
    let trimmed = Self.stripWrapping(text)
    guard trimmed.isEmpty == false else { return nil }

    let scheme: ServerAddressScheme
    let remainder: Substring
    if let separator = trimmed.range(of: "://") {
      guard let typed = ServerAddressScheme(rawValue: trimmed[..<separator.lowerBound].lowercased())
      else { return nil }
      scheme = typed
      remainder = trimmed[separator.upperBound...]
    } else {
      scheme = defaultScheme
      remainder = Substring(trimmed)
    }

    guard let parsed = URLComponents(string: "\(scheme.rawValue)://\(remainder)"),
      let host = parsed.percentEncodedHost, host.isEmpty == false
    else { return nil }

    var components = URLComponents()
    components.scheme = scheme.rawValue
    components.percentEncodedHost = host.lowercased()
    components.port = parsed.port
    components.percentEncodedPath = Self.basePath(parsed.percentEncodedPath)
    guard let url = components.url else { return nil }

    self.url = url
    self.scheme = scheme
    self.displayAddress =
      host.lowercased() + (parsed.port.map { ":\($0)" } ?? "") + components.percentEncodedPath
  }

  /// Whitespace, and the angle brackets or quotes that mail and chat apps wrap around a link.
  private static func stripWrapping(_ text: String) -> String {
    var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let pairs: [(Character, Character)] = [("<", ">"), ("\"", "\""), ("'", "'"), ("“", "”"), ("‘", "’")]
    while let first = result.first, let last = result.last, result.count >= 2,
      pairs.contains(where: { $0.0 == first && $0.1 == last })
    {
      result = String(result.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return result
  }

  /// The path up to the first web-client segment, without trailing or doubled slashes.
  private static func basePath(_ percentEncodedPath: String) -> String {
    var kept: [Substring] = []
    for segment in percentEncodedPath.split(separator: "/") {
      if webClientSegments.contains(segment.lowercased()) { break }
      kept.append(segment)
    }
    return kept.isEmpty ? "" : "/" + kept.joined(separator: "/")
  }
}
