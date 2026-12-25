import Foundation
import GRDB
import Persistence
import Testing

@Suite("Default RSS search reading")
struct DefaultRSSSearchReadingTests {
  private static let epoch = Date(timeIntervalSince1970: 2_000_000_000)

  // MARK: - Shows

  @Test("shows match title or author, folded for case and diacritics, in title order")
  func showsMatchTitleOrAuthor() async throws {
    let database = try AppDatabase.inMemory()
    let cafe = try await Self.subscribe(database, "https://a.example/a.xml", "Café Society", "Zed")
    let byAuthor = try await Self.subscribe(database, "https://a.example/b.xml", "Other", "Cafe Corp")
    _ = try await Self.subscribe(database, "https://a.example/c.xml", "Unrelated", "Nobody")
    let reading = DefaultRSSSearchReading(database: database)

    let page = try await reading.searchShows(query: "CAFE", limit: 10, offset: 0)

    #expect(page.rows.map(\.serverItemId) == ["rss:\(cafe)", "rss:\(byAuthor)"])
    #expect(page.rows.map(\.title) == ["Café Society", "Other"])
    #expect(page.hasMore == false)
  }

  @Test("every token must match, each in either column")
  func tokensAreAnded() async throws {
    let database = try AppDatabase.inMemory()
    let both = try await Self.subscribe(database, "https://a.example/a.xml", "Space Talk", "Jane")
    _ = try await Self.subscribe(database, "https://a.example/b.xml", "Space Race", "Bob")
    let reading = DefaultRSSSearchReading(database: database)

    let page = try await reading.searchShows(query: "jane  space", limit: 10, offset: 0)

    #expect(page.rows.map(\.serverItemId) == ["rss:\(both)"])
  }

  @Test("LIKE metacharacters never act as wildcards")
  func metacharactersAreEscaped() async throws {
    let database = try AppDatabase.inMemory()
    _ = try await Self.subscribe(database, "https://a.example/a.xml", "100% Real", nil)
    _ = try await Self.subscribe(database, "https://a.example/b.xml", "a_b", nil)
    _ = try await Self.subscribe(database, "https://a.example/c.xml", "axb", nil)
    let reading = DefaultRSSSearchReading(database: database)

    // The canonical fold turns `%`, `_` and `\\` into word breaks, so these reduce to no fragment
    // and match nothing rather than everything. `SearchLikePattern` still escapes what remains.
    for query in ["%", "_", "\\", "%%", "a%b"] {
      let page = try await reading.searchShows(query: query, limit: 10, offset: 0)
      #expect(page.rows.map(\.title).contains("axb") == false, "query \(query)")
    }
    let wildcard = try await reading.searchShows(query: "%", limit: 10, offset: 0)
    #expect(wildcard.rows.isEmpty)
  }

  @Test("a blank or punctuation-only query matches nothing")
  func blankQuery() async throws {
    let database = try AppDatabase.inMemory()
    _ = try await Self.subscribe(database, "https://a.example/a.xml", "Show", "Host")
    let reading = DefaultRSSSearchReading(database: database)

    #expect(try await reading.searchShows(query: "   ", limit: 10, offset: 0) == .empty)
    #expect(try await reading.searchEpisodes(query: "", limit: 10, offset: 0) == .empty)
  }

  @Test("show paging reports hasMore and continues at the offset")
  func showPaging() async throws {
    let database = try AppDatabase.inMemory()
    for name in ["Alpha", "Bravo", "Charlie"] {
      _ = try await Self.subscribe(database, "https://a.example/\(name).xml", "Pod \(name)", nil)
    }
    let reading = DefaultRSSSearchReading(database: database)

    let first = try await reading.searchShows(query: "pod", limit: 2, offset: 0)
    let second = try await reading.searchShows(query: "pod", limit: 2, offset: 2)

    #expect(first.rows.map(\.title) == ["Pod Alpha", "Pod Bravo"])
    #expect(first.hasMore)
    #expect(second.rows.map(\.title) == ["Pod Charlie"])
    #expect(second.hasMore == false)
  }

  // MARK: - Episodes

  @Test("episodes match title or synopsis line, newest first, and carry the show identity")
  func episodesMatchAndOrder() async throws {
    let database = try AppDatabase.inMemory()
    let feed = try await Self.subscribe(database, "https://a.example/a.xml", "Show", nil)
    try await Self.insertEpisode(database, feed, "old", title: "Rocket launch", at: 10)
    try await Self.insertEpisode(
      database, feed, "new", title: "Other", synopsisLine: "A ROCKET in the synopsis", at: 20)
    try await Self.insertEpisode(database, feed, "miss", title: "Nothing", at: 30)
    let reading = DefaultRSSSearchReading(database: database)

    let page = try await reading.searchEpisodes(query: "rocket", limit: 10, offset: 0)

    #expect(page.rows.map(\.episodeID) == ["new", "old"])
    #expect(page.rows.first?.itemID == "rss:\(feed)")
    #expect(page.rows.first?.showTitle == "Show")
    #expect(page.rows.first?.id == "rss:\(feed)/new")
    #expect(page.rows.first?.publishedAt == Self.epoch.addingTimeInterval(20))
    #expect(page.rows.first?.durationSeconds == 1_800)
  }

  @Test("episode tokens are ANDed across title and synopsis, with diacritic folding")
  func episodeTokensAnded() async throws {
    let database = try AppDatabase.inMemory()
    let feed = try await Self.subscribe(database, "https://a.example/a.xml", "Show", nil)
    try await Self.insertEpisode(
      database, feed, "hit", title: "Zoë in Paris", synopsisLine: "Eiffel", at: 1)
    try await Self.insertEpisode(database, feed, "half", title: "Zoe alone", at: 2)
    let reading = DefaultRSSSearchReading(database: database)

    let page = try await reading.searchEpisodes(query: "zoe eiffel", limit: 10, offset: 0)

    #expect(page.rows.map(\.episodeID) == ["hit"])
  }

  @Test("episode tokens are prefixes, not infixes, and follow edits and deletes")
  func episodePrefixAndSync() async throws {
    let database = try AppDatabase.inMemory()
    let feed = try await Self.subscribe(database, "https://a.example/a.xml", "Show", nil)
    try await Self.insertEpisode(database, feed, "a", title: "Subocean Mysteries", at: 1)
    try await Self.insertEpisode(database, feed, "b", title: "Oceanography today", at: 2)
    let reading = DefaultRSSSearchReading(database: database)

    let prefix = try await reading.searchEpisodes(query: "ocean", limit: 10, offset: 0)
    #expect(prefix.rows.map(\.episodeID) == ["b"])

    try await database.writeAsync { db in
      try db.execute(sql: "UPDATE rssEpisode SET title = 'Renamed' WHERE identityKey = 'b'")
    }
    #expect(try await reading.searchEpisodes(query: "ocean", limit: 10, offset: 0).rows.isEmpty)
    #expect(
      try await reading.searchEpisodes(query: "renam", limit: 10, offset: 0).rows.map(\.episodeID)
        == ["b"])

    try await database.writeAsync { db in
      try db.execute(sql: "DELETE FROM rssEpisode WHERE identityKey = 'b'")
    }
    #expect(try await reading.searchEpisodes(query: "renam", limit: 10, offset: 0).rows.isEmpty)
  }

  @Test("episode paging reports hasMore")
  func episodePaging() async throws {
    let database = try AppDatabase.inMemory()
    let feed = try await Self.subscribe(database, "https://a.example/a.xml", "Show", nil)
    for index in 0..<5 {
      try await Self.insertEpisode(
        database, feed, "e\(index)", title: "Match \(index)", at: Double(index))
    }
    let reading = DefaultRSSSearchReading(database: database)

    let first = try await reading.searchEpisodes(query: "match", limit: 3, offset: 0)
    let second = try await reading.searchEpisodes(query: "match", limit: 3, offset: 3)

    #expect(first.rows.map(\.episodeID) == ["e4", "e3", "e2"])
    #expect(first.hasMore)
    #expect(second.rows.map(\.episodeID) == ["e1", "e0"])
    #expect(second.hasMore == false)
  }

  // MARK: - Scale

  /// Correctness across many feeds and a large index. Speed at the 20,000-episode parser limit is
  /// `DefaultRSSSearchReadingBenchmarkTests`' job (opt-in); at that size this test cost about 11 s
  /// of a debug run and measured nothing.
  @Test("a 2,000-episode library across ten feeds answers a query")
  func twoThousandEpisodes() async throws {
    let database = try AppDatabase.inMemory()
    var feedList: [Int64] = []
    for index in 0..<10 {
      feedList.append(try await Self.subscribe(database, "https://a.example/\(index).xml", "Feed \(index)", "Host"))
    }
    let feeds = feedList
    try await database.writeAsync { db in
      for index in 0..<2_000 {
        var record = RSSEpisodeRecord(
          feedId: feeds[index % feeds.count], identityKey: "ep-\(index)",
          title: index % 500 == 0 ? "Needle episode \(index)" : "Episode number \(index) about topics",
          synopsisLine: "A one-line summary of episode \(index), café and more words here",
          enclosureURL: "https://audio.example/\(index).mp3",
          publishedAt: Self.epoch.addingTimeInterval(Double(index)), durationSeconds: 1_800,
          lastSeenGeneration: 0)
        try record.insert(db)
      }
    }
    let reading = DefaultRSSSearchReading(database: database)

    let page = try await reading.searchEpisodes(query: "needle", limit: 25, offset: 0)

    #expect(page.rows.count == 4)
    #expect(page.hasMore == false)
  }

  // MARK: - Helpers

  private static func subscribe(
    _ database: AppDatabase, _ url: String, _ title: String, _ author: String?
  ) async throws -> Int64 {
    try await RSSFeedStore(database: database).subscribe(
      feedURL: URL(string: url)!, title: title, author: author, synopsis: nil, artworkURL: nil,
      subscribedAt: Date())
  }

  private static func insertEpisode(
    _ database: AppDatabase, _ feed: Int64, _ key: String, title: String,
    synopsisLine: String? = nil, at offset: Double
  ) async throws {
    try await database.writeAsync { db in
      var record = RSSEpisodeRecord(
        feedId: feed, identityKey: key, title: title, synopsisLine: synopsisLine,
        enclosureURL: "https://audio.example/\(key).mp3",
        publishedAt: epoch.addingTimeInterval(offset), durationSeconds: 1_800,
        lastSeenGeneration: 0)
      try record.insert(db)
    }
  }
}
