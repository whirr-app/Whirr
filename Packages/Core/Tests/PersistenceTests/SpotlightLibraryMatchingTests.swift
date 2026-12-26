import Foundation
import GRDB
import Testing

@testable import Persistence

@Suite struct SpotlightLibraryMatchingTests {
  private struct Probe: SpotlightEpisodeDigesting {
    func episodeDigest(identityKey: String) -> String { "digest" }
  }

  @Test func matchesTitlesByKindAndPrioritisesListening() async throws {
    let seed = try await ReadingSeed.make()
    try seed.item("series", title: "River")
    try seed.item("ebook", .ebook, title: "River")
    let book = try seed.item("listen", title: "River Tales")
    try await seed.progress(book, currentTime: 32, isFinished: false)
    try seed.item("show", .podcast, title: "River")
    let reader = SpotlightLibraryReader(database: seed.database, digester: Probe())
    let rows = try await reader.matching(accountID: seed.accountId, kind: .book, query: "river")
    #expect(rows.map(\.itemID) == ["listen", "series"])
    let ebooks = try await reader.matching(accountID: seed.accountId, kind: .ebook, query: "river")
    #expect(ebooks.map(\.itemID) == ["ebook"])
    let mistyped = try await reader.matching(accountID: seed.accountId, kind: .show, query: "rivre")
    #expect(mistyped.map(\.itemID) == ["show"])
    #expect(try await reader.matching(accountID: nil, kind: .book, query: "river").isEmpty)
  }

  @Test func onlyTitleMatchesCanPlayEpisodesAcrossBothSources() async throws {
    let seed = try await ReadingSeed.make()
    let show = try seed.item("show", .podcast)
    try await seed.episode(of: show, "one", title: "Signal")
    try await seed.episode(of: show, "two", title: "Other", episodeDescription: "Signal")
    let feed = try await RSSFeedStore(database: seed.database).subscribe(
      feedURL: #require(URL(string: "https://example.org/rss")), title: "Native",
      author: nil, synopsis: nil, artworkURL: nil, subscribedAt: Date())
    try await seed.database.writeAsync { db in
      for title in ["Signal", "Another"] {
        var row = RSSEpisodeRecord(
          feedId: feed, identityKey: title, title: title, synopsisLine: "Signal",
          enclosureURL: "https://example.org/audio", lastSeenGeneration: 0)
        try row.insert(db)
      }
    }
    let reader = SpotlightLibraryReader(database: seed.database, digester: Probe())
    let mixed = try await reader.matching(accountID: seed.accountId, kind: .episode, query: "signal")
    #expect(mixed.map(\.title) == ["Signal", "Signal"])
    let native = try await reader.matching(accountID: nil, kind: .episode, query: "signal")
    #expect(native.map(\.episodeDigest) == ["digest"])
    let result = try #require(native.first)
    #expect(result.itemID == result.feedFingerprint)
    #expect(result.episodeID == nil)
    #expect(result.artworkURL == nil)
    #expect(result.feedURL == nil)
    let feeds = try await reader.matching(accountID: nil, kind: .show, query: "native")
    #expect(feeds.map(\.title) == ["Native"])
    #expect(feeds.first?.itemID == result.feedFingerprint)
    #expect(feeds.first?.feedURL == nil)
  }

  @Test func capsResultsAndRefusesPunctuationOnly() async throws {
    let seed = try await ReadingSeed.make()
    for index in 0...25 { try seed.item("item\(index)", title: "Flight \(index)") }
    let reader = SpotlightLibraryReader(database: seed.database, digester: Probe())
    #expect(try await reader.matching(accountID: seed.accountId, kind: .book, query: "flight").count == 20)
    #expect(try await reader.matching(accountID: seed.accountId, kind: .book, query: "*").isEmpty)
  }

  /// Siri asks the search index first; the scan finds what the index cannot (mid-word and
  /// canonical forms) only when the index has no title match.
  @Test func searchIndexAnswersFirstAndTheScanStillFindsTheRest() async throws {
    let seed = try await ReadingSeed.make()
    let show = try seed.item("show", .podcast)
    try await seed.episode(of: show, "word", title: "Harbour Lights")
    try await seed.episode(of: show, "inner", title: "Seaharbour")
    try seed.item("book", title: "Harbourmaster")
    let search = DefaultSearchReading(database: seed.database)
    let filters = BrowseFilters(categories: [.podcast])
    let indexed = try await search.searchEpisodes(
      query: "harbour", libraryIDs: nil, filters: filters, limit: 10, offset: 0, indexOnly: true)
    #expect(indexed.rows.map(\.entityID) == ["word"])
    let scanned = try await search.searchEpisodes(
      query: "harbour", libraryIDs: nil, filters: filters, limit: 10, offset: 0, indexOnly: false)
    #expect(Set(scanned.rows.map(\.entityID)) == ["word", "inner"])

    let reader = SpotlightLibraryReader(database: seed.database, digester: Probe())
    let first = try await reader.matching(accountID: seed.accountId, kind: .episode, query: "harbour")
    #expect(first.compactMap(\.episodeID) == ["word"])
    let fallback = try await reader.matching(accountID: seed.accountId, kind: .episode, query: "aharbour")
    #expect(fallback.compactMap(\.episodeID) == ["inner"])
    let book = try await reader.matching(accountID: seed.accountId, kind: .book, query: "harbourmaster")
    #expect(book.map(\.itemID) == ["book"])
  }

  /// The server scan falls back on the server index alone: a subscribed feed that matches must
  /// not hide a library title only the scan can find.
  @Test func aMatchingFeedStillLetsTheServerScanRun() async throws {
    let seed = try await ReadingSeed.make()
    let show = try seed.item("show", .podcast)
    try await seed.episode(of: show, "inner", title: "Seaharbour")
    let feed = try await RSSFeedStore(database: seed.database).subscribe(
      feedURL: #require(URL(string: "https://example.org/rss")), title: "Aharbour Radio",
      author: nil, synopsis: nil, artworkURL: nil, subscribedAt: Date())
    try await seed.database.writeAsync { db in
      var row = RSSEpisodeRecord(
        feedId: feed, identityKey: "native", title: "Aharbour Tonight", synopsisLine: nil,
        enclosureURL: "https://example.org/audio", lastSeenGeneration: 0)
      try row.insert(db)
    }
    let reader = SpotlightLibraryReader(database: seed.database, digester: Probe())
    let rows = try await reader.matching(accountID: seed.accountId, kind: .episode, query: "aharbour")
    #expect(Set(rows.map(\.title)) == ["Seaharbour", "Aharbour Tonight"])
  }
}
