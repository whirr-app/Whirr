import CryptoKit
import Foundation
import Persistence

/// A saved Shortcut can outlive a database restore. Only stable source identifiers cross the OS boundary.
public enum LibraryEntityID: Sendable, Hashable, RawRepresentable {
  case book(String)
  case ebook(String)
  case show(String)
  case episode(String, String)
  case author(String, String)
  case series(String, String)
  case rssShow(String)
  case rssEpisode(String, String)

  public init?(rawValue: String) {
    let parts = rawValue.split(separator: ":", omittingEmptySubsequences: false)
    guard let last = parts.last else { return nil }
    let fields = last.split(separator: "/", omittingEmptySubsequences: false).compactMap { $0.removingPercentEncoding }
    guard fields.allSatisfy({ !$0.isEmpty && !$0.contains("://") && !$0.contains(where: { $0.isNewline }) }) else {
      return nil
    }
    switch (parts.dropLast().joined(separator: ":"), fields.count) {
    case ("book", 1): self = .book(fields[0])
    case ("ebook", 1): self = .ebook(fields[0])
    case ("show:abs", 1): self = .show(fields[0])
    case ("episode:abs", 2): self = .episode(fields[0], fields[1])
    case ("author", 2): self = .author(fields[0], fields[1])
    case ("series", 2): self = .series(fields[0], fields[1])
    case ("show:rss", 1) where fields.allSatisfy(Self.isDigest): self = .rssShow(fields[0])
    case ("episode:rss", 2) where fields.allSatisfy(Self.isDigest): self = .rssEpisode(fields[0], fields[1])
    default: return nil
    }
    guard self.rawValue == rawValue else { return nil }
  }

  private static func isDigest(_ s: String) -> Bool {
    s.utf8.count == 64 && s.allSatisfy { $0.isHexDigit && !$0.isUppercase }
  }

  private static let unreserved = CharacterSet(
    charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

  public var rawValue: String {
    func part(_ value: String) -> String {
      value.addingPercentEncoding(withAllowedCharacters: Self.unreserved) ?? ""
    }
    switch self {
    case .book(let id): return "book:" + part(id)
    case .ebook(let id): return "ebook:" + part(id)
    case .show(let id): return "show:abs:" + part(id)
    case .episode(let id, let episode): return "episode:abs:" + part(id) + "/" + part(episode)
    case .author(let library, let id): return "author:" + part(library) + "/" + part(id)
    case .series(let library, let id): return "series:" + part(library) + "/" + part(id)
    case .rssShow(let feed): return "show:rss:" + feed
    case .rssEpisode(let feed, let digest): return "episode:rss:" + feed + "/" + digest
    }
  }

  public static func domain(binding: String, library: String) -> String {
    binding + "." + hex(library)
  }

  /// A library's books, shows, authors and series spread over 64 child domains by a hash of the
  /// entity id, so one changed row rewrites a sixty-fourth of the library, not all of it.
  /// The bucket stays in the second part: CoreSpotlight documents domains as two period-free parts.
  public static func catalogueDomain(binding: String, library: String, entity: String) -> String {
    let bucket = (Data(SHA256.hash(data: Data(entity.utf8))).first ?? 0) & 0x3f
    return domain(binding: binding, library: library) + "-b" + String(format: "%02x", bucket)
  }

  /// Fixed length and period-free, so no domain is a string prefix of another and a domain delete
  /// can never reach a second show.
  public static func personalDomain(binding: String, show: String) -> String {
    binding + ".episodes-" + hex(show)
  }

  private static func hex(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
  }
}
