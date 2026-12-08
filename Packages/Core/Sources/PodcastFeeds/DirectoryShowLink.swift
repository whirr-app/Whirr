import Foundation

/// A pasted show link that names an iTunes directory ID, resolved to a feed by one Lookup request
/// (ADR 0004 class 3, amended 2026-12-02). Parsing alone never contacts the link's host.
///
/// Accepted: Apple Podcasts links (`podcasts.apple.com` or `itunes.apple.com`, optional two-letter
/// storefront first, a `podcast` segment, and an `id<digits>` segment; an `?i=` episode query is
/// ignored because the path ID is the show's) and Overcast's `overcast.fm/itunes<digits>` links.
/// Overcast's `+code` links and other apps' short links carry no ID and are not recognised.
public struct DirectoryShowLink: Sendable, Equatable {
  public let showID: String
  /// Lowercased two-letter store the link names, which a store-limited show may need.
  public let storefront: String?

  static let maximumIDDigits = 12

  public init?(url: URL) {
    guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
      url.user == nil, url.password == nil,
      let host = url.host?.lowercased()
    else { return nil }
    let segments = url.path.split(separator: "/").map(String.init)
    switch host {
    case "podcasts.apple.com", "itunes.apple.com":
      guard let parsed = Self.apple(segments) else { return nil }
      self = parsed
    case "overcast.fm", "www.overcast.fm":
      guard let first = segments.first, first.hasPrefix("itunes"),
        let id = Self.digits(first.dropFirst("itunes".count))
      else { return nil }
      self.init(showID: id, storefront: nil)
    default:
      return nil
    }
  }

  private init(showID: String, storefront: String?) {
    self.showID = showID
    self.storefront = storefront
  }

  private static func apple(_ segments: [String]) -> DirectoryShowLink? {
    var rest = segments[...]
    var storefront: String?
    if let first = rest.first, first.count == 2, first.allSatisfy({ $0.isASCII && $0.isLetter }) {
      storefront = first.lowercased()
      rest = rest.dropFirst()
    }
    guard rest.first == "podcast" else { return nil }
    for segment in rest.dropFirst().reversed() where segment.hasPrefix("id") {
      if let id = digits(segment.dropFirst(2)) {
        return DirectoryShowLink(showID: id, storefront: storefront)
      }
    }
    return nil
  }

  private static func digits(_ text: Substring) -> String? {
    guard text.isEmpty == false, text.count <= maximumIDDigits,
      text.allSatisfy({ $0.isASCII && $0.isNumber })
    else { return nil }
    return String(text)
  }
}
