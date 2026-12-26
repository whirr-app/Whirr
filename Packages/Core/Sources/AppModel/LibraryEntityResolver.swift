import Foundation
import Persistence

extension LibraryEntityID {
  public init?(_ row: SpotlightLibraryEntry) {
    let fields = [row.title, row.author, row.showTitle, row.series, row.narrator]
    guard
      !fields.compactMap({ $0 }).contains(where: { value in
        (value.contains("://")
          || value.contains(".") && (value.contains("?") || value.localizedCaseInsensitiveContains("www.")))
          && SearchModel.isLinkShaped(value)
      })
    else { return nil }
    if let feed = row.feedFingerprint {
      switch row.kind {
      case .show: self = .rssShow(feed)
      case .episode:
        guard let digest = row.episodeDigest else { return nil }
        self = .rssEpisode(feed, digest)
      default: return nil
      }
    } else {
      guard let library = row.libraryID else { return nil }
      switch row.kind {
      case .book: self = .book(row.itemID)
      case .ebook: self = .ebook(row.itemID)
      case .show: self = .show(row.itemID)
      case .episode:
        guard let episode = row.episodeID else { return nil }
        self = .episode(row.itemID, episode)
      case .author: self = .author(library, row.itemID)
      case .series: self = .series(library, row.itemID)
      }
    }
    guard Self(rawValue: rawValue) == self else { return nil }
  }

  var serverID: String? {
    switch self {
    case .book(let id), .ebook(let id), .show(let id), .episode(let id, _), .author(_, let id), .series(_, let id):
      return id
    default: return nil
    }
  }
  var kind: SpotlightLibraryEntry.Kind {
    switch self {
    case .book: .book
    case .ebook: .ebook
    case .show, .rssShow: .show
    case .episode, .rssEpisode: .episode
    case .author: .author
    case .series: .series
    }
  }
  var fingerprint: String? {
    switch self {
    case .rssShow(let id), .rssEpisode(let id, _): return id
    default: return nil
    }
  }
}

public struct LibraryEntityResolver: Sendable {
  public let reader: SpotlightLibraryReader
  public let accountID: Int64?
  public init(reader: SpotlightLibraryReader, accountID: Int64?) {
    self.reader = reader
    self.accountID = accountID
  }

  public func resolve(_ identifiers: [String]) async throws -> [SpotlightLibraryEntry] {
    let ids = identifiers.compactMap(LibraryEntityID.init(rawValue:))
    guard !ids.isEmpty else { return [] }
    // Never project whole shows: skip episode statements unless an episode was asked for, and
    // read only the asked-for server episodes.
    let episodes = ids.compactMap { id -> String? in
      guard case .episode(_, let episode) = id else { return nil }
      return episode
    }
    let rows = try await reader.entries(
      accountID: accountID, personalOnly: false, itemIDs: Set(ids.compactMap(\.serverID)),
      feedFingerprints: Set(ids.compactMap(\.fingerprint)), kinds: Set(ids.map(\.kind)),
      episodeIDs: Set(episodes))
    let byID = Dictionary(grouping: rows, by: LibraryEntityID.init)
    return ids.compactMap { id in
      guard let matches = byID[id], matches.count == 1 else { return nil }
      return matches.first
    }
  }

  public func suggestions(kind: SpotlightLibraryEntry.Kind) async throws -> [SpotlightLibraryEntry] {
    let rows = try await reader.entries(accountID: accountID, personalOnly: true, kinds: [kind])
    return Array(
      rows.filter { row in
        guard row.kind == kind else { return false }
        // The other flags describe listening, which an ebook, author or series never has.
        switch kind {
        case .ebook, .author, .series: return true
        case .book, .show, .episode: return row.inProgress || row.queued || row.downloaded
        }
      }.sorted { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }.prefix(50))
  }

  public static func pickEpisode(_ rows: [SpotlightLibraryEntry]) -> SpotlightLibraryEntry? {
    let episodes = rows.filter { $0.kind == .episode && $0.episodeID != nil && !$0.finished }
    let active = episodes.filter(\.continueEpisode).max {
      ($0.lastActivity ?? .distantPast) < ($1.lastActivity ?? .distantPast)
    }
    return active ?? episodes.max { ($0.publishedAt ?? .distantPast) < ($1.publishedAt ?? .distantPast) }
  }
}
