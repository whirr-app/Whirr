import Foundation
import GRDB

extension SpotlightLibraryReader {
  /// Search readers rank candidates. Re-read those identities in the visibility projection,
  /// preserving rank only for current titles. Never promote a match on an episode synopsis.
  public func matching(
    accountID: Int64?, kind: SpotlightLibraryEntry.Kind, query: String
  ) async throws -> [SpotlightLibraryEntry] {
    guard query.utf8.count <= 1024, kind != .author, kind != .series else { return [] }
    let tokens = SearchQueryNormalizer.tokens(SearchQueryNormalizer.canonicalize(query))
    guard !tokens.isEmpty, tokens.count <= 32 else { return [] }

    // RSS search is index-only already. The server scan runs only when the server index finds
    // no title, whatever the feeds found; close matches only when nothing matched at all.
    let rss = await native.isEnabled() ? try await rssCandidates(kind, query) : []
    var server: [Candidate] = []
    if accountID != nil {
      server = try await serverCandidates(kind, query, mode: .index).filter { $0.matches(tokens, close: false) }
      if server.isEmpty {
        server = try await serverCandidates(kind, query, mode: .scan).filter { $0.matches(tokens, close: false) }
      }
    }
    let strict = rss.filter { $0.matches(tokens, close: false) } + server
    let close = strict.isEmpty && accountID != nil
    let candidates =
      close
      ? try await serverCandidates(kind, query, mode: .close).filter { $0.matches(tokens, close: true) }
      : strict
    guard !candidates.isEmpty else { return [] }
    let rows = try await project(candidates, kind, accountID)
    let ranks = Dictionary(
      candidates.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
    let matches = rows.compactMap { entry -> (SpotlightLibraryEntry, Int)? in
      guard entry.kind == kind,
        let rank = ranks[Candidate(item: entry.itemID, episode: entry.episodeID, title: entry.title)]
      else { return nil }
      return (entry, rank)
    }
    let exact = SearchQueryNormalizer.normalize(query)
    return matches.map { entry, rank in
      (entry, rank, SearchQueryNormalizer.normalize(entry.title) == exact)
    }.sorted { lhs, rhs in
      if lhs.0.inProgress != rhs.0.inProgress { return lhs.0.inProgress }
      if lhs.0.downloaded != rhs.0.downloaded { return lhs.0.downloaded }
      if lhs.2 != rhs.2 { return lhs.2 }
      return lhs.1 < rhs.1
    }.prefix(20).map { entry, _, _ in
      // Local keys are needed for the rank join only. Resolve the stable identifier
      // again against the live graph if the user later opens or plays this match.
      guard let fingerprint = entry.feedFingerprint else { return entry }
      return SpotlightLibraryEntry(
        kind: entry.kind, title: entry.title, itemID: fingerprint,
        feedFingerprint: fingerprint, episodeDigest: entry.episodeDigest, author: entry.author,
        showTitle: entry.showTitle, publishedAt: entry.publishedAt, duration: entry.duration)
    }
  }

  private struct Candidate: Hashable, Sendable {
    let item: String
    let episode: String?
    let title: String

    func matches(_ tokens: [String], close: Bool) -> Bool {
      let canonical = SearchQueryNormalizer.canonicalize(title)
      return tokens.allSatisfy { token in
        if close {
          return FuzzyTokenMatch.bestDistance(
            token: token, in: canonical, budget: FuzzyTokenMatch.budget(for: token)) != nil
        }
        return canonical.contains(token)
      }
    }
  }

  enum ServerSearch { case index, scan, close }

  private func serverCandidates(
    _ kind: SpotlightLibraryEntry.Kind, _ query: String, mode: ServerSearch
  ) async throws -> [Candidate] {
    let reader = DefaultSearchReading(database: database)
    let category: ItemMediaCategory =
      switch kind {
      case .book: .audiobook
      case .ebook: .ebook
      default: .podcast
      }
    let filters = BrowseFilters(categories: [category])
    let page: SearchPage
    switch (kind == .episode, mode) {
    case (true, .index), (true, .scan):
      page = try await reader.searchEpisodes(
        query: query, libraryIDs: nil, filters: filters, limit: 100, offset: 0, indexOnly: mode == .index)
    case (true, .close):
      page = try await reader.closeMatchEpisodes(
        query: query, libraryIDs: nil, filters: filters, limit: 100)
    case (false, .index), (false, .scan):
      page = try await reader.searchItems(
        query: query, libraryIDs: nil, filters: filters, limit: 100, offset: 0, indexOnly: mode == .index)
    case (false, .close):
      page = try await reader.closeMatchItems(
        query: query, libraryIDs: nil, filters: filters, limit: 100)
    }
    return page.rows.map {
      Candidate(
        item: $0.parentItemID ?? $0.entityID, episode: $0.kind == .episode ? $0.entityID : nil,
        title: $0.title)
    }
  }

  private func rssCandidates(_ kind: SpotlightLibraryEntry.Kind, _ query: String) async throws
    -> [Candidate]
  {
    let reader = DefaultRSSSearchReading(database: database)
    switch kind {
    case .show:
      return try await reader.searchShows(query: query, limit: 100, offset: 0).rows.map {
        Candidate(item: $0.serverItemId, episode: nil, title: $0.title)
      }
    case .episode:
      return try await reader.searchEpisodes(query: query, limit: 100, offset: 0).rows.map {
        Candidate(item: $0.itemID, episode: $0.episodeID, title: $0.title)
      }
    default:
      return []
    }
  }

  private func project(
    _ candidates: [Candidate], _ kind: SpotlightLibraryEntry.Kind, _ accountID: Int64?
  ) async throws -> [SpotlightLibraryEntry] {
    let ids = Set(candidates.map(\.item))
    let abs = ids.filter { !PodcastSourceIdentity.hasReservedPrefix($0) }
    let native = Set(ids.compactMap { PodcastSourceIdentity(itemId: $0)?.rssFeedId })
    let episodeIDs = try Self.json(Set(candidates.compactMap(\.episode)))
    return try await database.readAsync { db in
      var rows: [SpotlightLibraryEntry] = []
      if let accountID, !abs.isEmpty {
        let args: StatementArguments = ["account": accountID, "ids": try Self.json(abs)]
        if kind == .episode {
          rows += try episodes(
            db, sql: Self.selectedEpisodes, arguments: args + ["matches": episodeIDs],
            filter: Self.matchFilter)
        } else {
          rows += try Self.catalogue(db, args, scope: .selected)
        }
      }
      if !native.isEmpty {
        let fingerprints = try String.fetchAll(
          db,
          sql: """
            SELECT podcastFeedFingerprint FROM rssFeed
            WHERE id IN (SELECT value FROM json_each(?)) AND podcastFeedFingerprint IS NOT NULL
            """, arguments: [try Self.json(Set(native.map { String($0) }))])
        let args: StatementArguments = ["fingerprints": try Self.json(Set(fingerprints)), "feed": nil]
        if kind == .episode {
          rows += try episodes(
            db, sql: Self.nativeEpisodes, arguments: args + ["matches": episodeIDs],
            filter: Self.matchFilter)
        } else {
          rows += try Self.feeds(db, args)
        }
      }
      return rows
    }
  }

  // Limit both RSS digest work and materialised rows. The caller checks the item/episode pair.
  static let matchFilter = """

    SELECT * FROM ranked WHERE episodeID IN (SELECT value FROM json_each(:matches))
    """
}
