import Foundation
import GRDB
import TestSupport
import Testing

@testable import Persistence

/// v115: what a feed declares (show type, episode type, links) and the per-show episode sort.
@Suite(.timeLimit(.minutes(1))) struct RSSShowTypeAndSortTests {
  private static let url = URL(string: "https://example.com/e.mp3")!

  // MARK: - Migration

  @Test func v115AddsTheNullableColumnsAndKeepsExistingRows() throws {
    var configuration = Configuration()
    configuration.prepareDatabase { db in
      try db.execute(sql: "PRAGMA foreign_keys = ON")
      SchemaV1.registerSearchFunctions(db)
    }
    let queue = try DatabaseQueue(configuration: configuration)
    try SchemaV1.migrator().migrate(queue, upTo: "v114")
    try queue.write { db in
      try db.execute(
        sql: "INSERT INTO rssFeed (feedURL, subscribedAt, etag, lastModified) VALUES (?, ?, 'e', 'm')",
        arguments: ["https://existing.example/feed", Date()])
      try db.execute(
        sql:
          "INSERT INTO rssEpisode (feedId, identityKey, enclosureURL, lastSeenGeneration) VALUES (1, 'k', 'https://x.example/a.mp3', 1)"
      )
      try db.execute(sql: "INSERT INTO rssFeedSettings (feedId, keepLatest) VALUES (1, 4)")
    }

    try SchemaV1.migrator().migrate(queue)

    try queue.read { db in
      let feed = try #require(try Row.fetchOne(db, sql: "SELECT * FROM rssFeed"))
      #expect(feed["showType"] as String? == nil)
      #expect(feed["websiteURL"] as String? == nil)
      // Cleared so the next refresh is a full fetch that fills the new columns.
      #expect(feed["etag"] as String? == nil)
      #expect(feed["lastModified"] as String? == nil)
      let episode = try #require(try Row.fetchOne(db, sql: "SELECT * FROM rssEpisode"))
      #expect(episode["episodeType"] as String? == nil)
      #expect(episode["linkURL"] as String? == nil)
      let settings = try #require(try Row.fetchOne(db, sql: "SELECT * FROM rssFeedSettings"))
      #expect(settings["episodeSortOrder"] as String? == nil)
      #expect(settings["keepLatest"] as Int? == 4)
    }
  }

  @Test func episodeSortOrderIsCheckedButNullable() async throws {
    let database = try AppDatabase.inMemory()
    let feedId = try await subscribe(database)
    try await database.writeAsync { db in
      try db.execute(
        sql: "INSERT INTO rssFeedSettings (feedId, episodeSortOrder) VALUES (?, 'oldestFirst')", arguments: [feedId])
      try db.execute(sql: "UPDATE rssFeedSettings SET episodeSortOrder = NULL WHERE feedId = ?", arguments: [feedId])
    }
    await #expect(throws: DatabaseError.self) {
      try await database.writeAsync { db in
        try db.execute(
          sql: "UPDATE rssFeedSettings SET episodeSortOrder = 'sideways' WHERE feedId = ?", arguments: [feedId])
      }
    }
  }

  // MARK: - Stores

  @Test func channelMetadataAndEpisodeDeclarationsRoundTrip() async throws {
    let database = try AppDatabase.inMemory()
    let feedId = try await subscribe(database)
    try await RSSFeedStore(database: database).applyChannelMetadata(
      feedId: feedId, title: "Show", author: nil, synopsis: nil, language: nil, artworkURL: nil,
      showType: "serial", websiteURL: URL(string: "https://example.com/show"), refreshedAt: Date())
    _ = try await RSSEpisodeStore(database: database).applyRefresh(
      feedId: feedId,
      episodes: [
        RSSEpisodeUpsert(
          identityKey: "a", enclosureURL: Self.url, episodeType: "trailer",
          linkURL: URL(string: "https://example.com/a"))
      ])

    let feed = try #require(try await RSSFeedStore(database: database).fetchFeed(feedId: feedId))
    #expect(feed.showType == "serial")
    #expect(feed.websiteURL == "https://example.com/show")
    let episode = try await database.readAsync { db in
      try RSSEpisodeRecord.fetchOne(db, sql: "SELECT * FROM rssEpisode WHERE feedId = ?", arguments: [feedId])
    }
    #expect(episode?.episodeType == "trailer")
    #expect(episode?.linkURL == "https://example.com/a")

    // A later refresh overwrites, including back to nil.
    _ = try await RSSEpisodeStore(database: database).applyRefresh(
      feedId: feedId, episodes: [RSSEpisodeUpsert(identityKey: "a", enclosureURL: Self.url)])
    let cleared = try await database.readAsync { db in
      try RSSEpisodeRecord.fetchOne(db, sql: "SELECT * FROM rssEpisode WHERE feedId = ?", arguments: [feedId])
    }
    #expect(cleared?.episodeType == nil && cleared?.linkURL == nil)
  }

  @Test func theSortWriterUpsertsAndClears() async throws {
    let database = try AppDatabase.inMemory()
    let feedId = try await subscribe(database)
    let store = RSSFeedSettingsStore(database: database)
    #expect(try await store.episodeSortOrder(feedId: feedId) == nil)

    try await store.setKeepLatestOverride(feedId: feedId, count: 3)
    try await store.setEpisodeSortOrder(feedId: feedId, order: .oldestFirst)
    #expect(try await store.episodeSortOrder(feedId: feedId) == .oldestFirst)
    #expect(try await store.settings(feedId: feedId)?.keepLatest == 3)
    #expect(try await store.settings(feedId: feedId)?.episodeSortOrder == "oldestFirst")

    // Whole-row writers leave the sort alone.
    try await store.updateSettings(
      feedId: feedId, autoDownload: .inherit, keepLatest: 5, deleteAfterPlayed: nil, rateStep: nil,
      includeInLatest: true)
    #expect(try await store.episodeSortOrder(feedId: feedId) == .oldestFirst)

    try await store.setEpisodeSortOrder(feedId: feedId, order: nil)
    #expect(try await store.episodeSortOrder(feedId: feedId) == nil)
    await #expect(throws: RSSFeedSettingsStoreError.feedNotFound) {
      try await store.setEpisodeSortOrder(feedId: 999, order: .newestFirst)
    }
  }

  // MARK: - Reader

  @Test func episodesOrderNewestFirstByDefaultAndOldestFirstWhenChosen() async throws {
    let database = try AppDatabase.inMemory()
    let feedId = try await subscribe(database)
    try await seedEpisodes(database, feedId: feedId)
    let reading = RSSPodcastReading(database: database)
    let itemId = "rss:\(feedId)"

    #expect(
      try #require(await first(reading.observeEpisodes(itemId: itemId))).map(\.id) == ["d", "c", "b", "a", "undated"])
    #expect(reading.showFacts(itemId: itemId)?.effectiveSortOrder == .newestFirst)

    try await RSSFeedSettingsStore(database: database).setEpisodeSortOrder(feedId: feedId, order: .oldestFirst)
    #expect(
      try #require(await first(reading.observeEpisodes(itemId: itemId))).map(\.id) == ["a", "b", "c", "d", "undated"])
    #expect(reading.showFacts(itemId: itemId)?.storedSortOrder == .oldestFirst)
  }

  @Test func theFirstFramePrefixTakesTheOrder() async throws {
    let database = try AppDatabase.inMemory()
    let feedId = try await subscribe(database)
    try await seedEpisodes(database, feedId: feedId)
    try await RSSFeedSettingsStore(database: database).setEpisodeSortOrder(feedId: feedId, order: .oldestFirst)
    let reading = RSSPodcastReading(database: database)

    let prefix = try #require(reading.episodePrefix(itemId: "rss:\(feedId)", limit: 2))
    #expect(prefix.episodes.map(\.id) == ["a", "b"])
    #expect(prefix.isComplete == false)
    let observed = try #require(await first(reading.observeEpisodes(itemId: "rss:\(feedId)")))
    #expect(Array(observed.prefix(2)).map(\.id) == prefix.episodes.map(\.id))
  }

  @Test func aSerialShowDefaultsToOldestFirstUnlessTheListenerChoosesOtherwise() async throws {
    let database = try AppDatabase.inMemory()
    let feedId = try await subscribe(database)
    try await seedEpisodes(database, feedId: feedId)
    try await RSSFeedStore(database: database).applyChannelMetadata(
      feedId: feedId, title: "Serial", author: nil, synopsis: nil, language: nil, artworkURL: nil,
      showType: "serial", websiteURL: nil, refreshedAt: Date())
    let reading = RSSPodcastReading(database: database)
    let itemId = "rss:\(feedId)"

    #expect(
      try #require(await first(reading.observeEpisodes(itemId: itemId))).map(\.id) == ["a", "b", "c", "d", "undated"])
    #expect(try #require(reading.episodePrefix(itemId: itemId, limit: 2)).episodes.map(\.id) == ["a", "b"])
    let facts = try #require(reading.showFacts(itemId: itemId))
    #expect(facts.isSerial && facts.storedSortOrder == nil && facts.effectiveSortOrder == .oldestFirst)

    try await RSSFeedSettingsStore(database: database).setEpisodeSortOrder(feedId: feedId, order: .newestFirst)
    #expect(
      try #require(await first(reading.observeEpisodes(itemId: itemId))).map(\.id) == ["d", "c", "b", "a", "undated"])
    #expect(try #require(reading.showFacts(itemId: itemId)).effectiveSortOrder == .newestFirst)

    // An episodic show with the same rows stays newest first.
    try await RSSFeedStore(database: database).applyChannelMetadata(
      feedId: feedId, title: "Serial", author: nil, synopsis: nil, language: nil, artworkURL: nil,
      showType: "episodic", websiteURL: nil, refreshedAt: Date())
    try await RSSFeedSettingsStore(database: database).setEpisodeSortOrder(feedId: feedId, order: nil)
    #expect(
      try #require(await first(reading.observeEpisodes(itemId: itemId))).map(\.id) == ["d", "c", "b", "a", "undated"])
  }

  @Test func theObservationReemitsWhenTheSortChanges() async throws {
    let database = try AppDatabase.inMemory()
    let feedId = try await subscribe(database)
    try await seedEpisodes(database, feedId: feedId)
    let reading = RSSPodcastReading(database: database)
    var iterator = reading.observeEpisodes(itemId: "rss:\(feedId)").makeAsyncIterator()
    #expect(try #require(await iterator.next()).first?.id == "d")
    try await RSSFeedSettingsStore(database: database).setEpisodeSortOrder(feedId: feedId, order: .oldestFirst)
    #expect(try #require(await iterator.next()).first?.id == "a")
  }

  @Test func episodesCarryTheirTypeAndLinkIncludingTheCardLookup() async throws {
    let database = try AppDatabase.inMemory()
    let feedId = try await subscribe(database)
    _ = try await RSSEpisodeStore(database: database).applyRefresh(
      feedId: feedId,
      episodes: [
        RSSEpisodeUpsert(
          identityKey: "t", enclosureURL: Self.url, publishedAt: Date(timeIntervalSince1970: 20),
          episodeType: "bonus", linkURL: URL(string: "https://example.com/t")),
        RSSEpisodeUpsert(identityKey: "plain", enclosureURL: Self.url, publishedAt: Date(timeIntervalSince1970: 10)),
      ])
    let reading = RSSPodcastReading(database: database)
    let list = try #require(await first(reading.observeEpisodes(itemId: "rss:\(feedId)")))
    #expect(list.map(\.episodeType) == ["bonus", nil])
    #expect(list.map(\.linkURL?.absoluteString) == ["https://example.com/t", nil])
    let card = try #require(try await reading.episode(itemID: "rss:\(feedId)", episodeID: "t"))
    #expect(card.episode.episodeType == "bonus")
    #expect(card.episode.linkURL?.absoluteString == "https://example.com/t")
  }

  @Test func showFactsCarryTheWebsiteAndIgnoreAnUnknownStoredSort() async throws {
    let database = try AppDatabase.inMemory()
    let feedId = try await subscribe(database)
    try await RSSFeedStore(database: database).applyChannelMetadata(
      feedId: feedId, title: "S", author: nil, synopsis: nil, language: nil, artworkURL: nil,
      showType: nil, websiteURL: URL(string: "https://example.com/site"), refreshedAt: Date())
    let reading = RSSPodcastReading(database: database)
    let facts = try #require(await first(reading.observeShowFacts(itemId: "rss:\(feedId)")))
    #expect(facts?.websiteURL?.absoluteString == "https://example.com/site")
    #expect(facts?.isSerial == false)
    #expect(RSSEpisodeSortOrder.parse("future") == nil)
    for itemId in ["abs-item-1", "rss:999"] {
      #expect(try #require(await first(reading.observeShowFacts(itemId: itemId))) == nil)
    }
  }

  // MARK: - Helpers

  /// Four dated episodes (a oldest) and one undated, which sorts last in either order.
  private func seedEpisodes(_ database: AppDatabase, feedId: Int64) async throws {
    var episodes = ["a", "b", "c", "d"].enumerated().map { index, key in
      RSSEpisodeUpsert(
        identityKey: key, enclosureURL: Self.url, publishedAt: Date(timeIntervalSince1970: Double(10 * (index + 1))))
    }
    episodes.append(RSSEpisodeUpsert(identityKey: "undated", enclosureURL: Self.url))
    _ = try await RSSEpisodeStore(database: database).applyRefresh(feedId: feedId, episodes: episodes)
  }

  private func subscribe(_ database: AppDatabase) async throws -> Int64 {
    try await RSSFeedStore(database: database).subscribe(
      feedURL: URL(string: "https://example.com/\(UUID().uuidString).xml")!, title: "Show",
      author: nil, synopsis: nil, artworkURL: nil, subscribedAt: Date())
  }

  private func first<T: Sendable>(_ stream: AsyncStream<T>) async -> T? {
    for await value in stream { return value }
    return nil
  }
}
