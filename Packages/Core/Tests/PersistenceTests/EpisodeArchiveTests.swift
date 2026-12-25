import Foundation
import GRDB
import Persistence
import Testing

@Suite struct EpisodeArchiveTests {
  @Test func bulkRestoreAndRetention() async throws {
    let db = try AppDatabase.inMemory()
    let feeds = RSSFeedStore(database: db)
    let feed = try await feeds.subscribe(
      feedURL: URL(string: "https://example.org/bulk")!, title: "Bulk",
      author: nil, synopsis: nil, artworkURL: nil, subscribedAt: Date())
    try await db.writeAsync { connection in
      try connection.execute(
        sql: """
          WITH RECURSIVE numbers(n) AS (VALUES (1) UNION ALL SELECT n + 1 FROM numbers WHERE n < 1000)
          INSERT INTO rssEpisode (feedId, identityKey, title, enclosureURL, lastSeenGeneration)
          SELECT ?, 'key' || n, 'Episode ' || n, 'https://example.org/' || n || '.mp3', 0 FROM numbers
          """, arguments: [feed])
    }
    let store = EpisodeArchiveStore(database: db)
    let ids = Set((1...1000).compactMap { ListeningIdentity.rssEpisode(feedID: feed, episodeID: "key\($0)") })
    let batch = try await store.set(ids, archived: true)
    #expect(batch.count == 1000)
    let key = try #require(ids.first)
    let restored = try await store.set([key], archived: false)
    let undone = try await store.undo(batch)
    #expect(undone.count == 999)
    #expect(undone.skipped == 1)
    try await store.expire(undone)
    _ = try await store.undo(restored)
    try await db.writeAsync { connection in
      try connection.execute(sql: "UPDATE rssFeed SET refreshGeneration = 1")
    }
    let sweep = try await RSSEpisodeStore(database: db).sweepDroppedEpisodes(feedId: feed)
    #expect(sweep.deleted == 999)
    var archive = store.observe().makeAsyncIterator()
    let retained = try #require(await archive.next())
    #expect(retained.map(\.id) == [key])
    #expect(retained.first?.available == false)
    try await feeds.unsubscribe(feedId: feed)
    #expect(await archive.next()?.isEmpty == true)
    #expect(try await store.set([key], archived: true).count == 0)
  }

  @Test func reversibleInbox() async throws {
    let db = try AppDatabase.inMemory()
    let feed = try await RSSFeedStore(database: db).subscribe(
      feedURL: URL(string: "https://example.org/show")!, title: "Show", author: nil,
      synopsis: nil, artworkURL: nil, subscribedAt: Date())
    try await db.writeAsync { connection in
      for key in 1...2 {
        var episode = RSSEpisodeRecord(
          feedId: feed, identityKey: String(key), title: String(key),
          enclosureURL: "https://example.org/\(key).mp3", publishedAt: Date(timeIntervalSince1970: Double(key)),
          durationSeconds: 300, lastSeenGeneration: 0)
        try episode.insert(connection)
      }
    }
    let store = EpisodeArchiveStore(database: db)
    let key = try #require(ListeningIdentity.rssEpisode(feedID: feed, episodeID: "2"))
    try await db.writeAsync { connection in
      for key in ["1", "2"] {
        try connection.execute(
          sql:
            "INSERT INTO rssEpisodeNotificationLedger (feedId, identityKey, disposition, firstSeenAt) VALUES (?, ?, 'pending', ?)",
          arguments: [feed, key, Date()])
      }
    }
    let action = try await store.set([key], archived: true)
    #expect(action.count == 1)
    var latest = RSSLatestPodcastEpisodesReading(database: db).observeLatestPodcastEpisodes(
      cutoff: { .distantPast }, limit: 1
    ).makeAsyncIterator()
    #expect(await latest.next()?.first?.id == "rss:\(feed)/1")
    let candidates = ["1", "2"].map {
      RSSNotificationCandidate(feedID: feed, identityKey: $0, showTitle: "S", episodeTitle: $0, publishedAt: Date())
    }
    let ledger = RSSNotificationLedgerStore(database: db)
    #expect(try await ledger.markScheduled(candidates, requestID: "mixed") == 0)
    let reading = RSSPodcastReading(database: db)
    let prefix = try #require(reading.episodePrefix(itemId: key.itemID, limit: 1))
    #expect(prefix.episodes.map(\.id) == ["1"])
    #expect(prefix.archiveCounts == .init(total: 1, played: 0, downloaded: 0))
    #expect(!prefix.isComplete)
    #expect(reading.episodePrefix(itemId: key.itemID, limit: 0)?.archiveCounts == prefix.archiveCounts)
    var all = reading.observeEpisodes(itemId: key.itemID).makeAsyncIterator()
    #expect(await all.next()?.first(where: { $0.id == "2" })?.isArchived == true)
    let downloads = try RSSDownloadStore(database: db)
    let row = try await db.readAsync {
      try Int64.fetchOne($0, sql: "SELECT id FROM rssEpisode WHERE identityKey = '2'")
    }
    let rowID = try #require(row)
    await #expect(throws: RSSDownloadStoreError.archivedEpisode) {
      try await downloads.claimOrCreateAsync(
        episodeId: rowID, relativePath: "file.mp3", expectedBytes: nil, origin: .automatic)
    }
    let restore = try await store.set([key], archived: false)
    #expect(try await ledger.markScheduled([candidates[1]], requestID: "restored") == 0)
    #expect(try await ledger.markScheduled([candidates[0]], requestID: "other") == 1)
    #expect(try await store.undo(action).count == 0)
    #expect(try await store.undo(restore).count == 1)
    #expect(try await store.undo(action).count == 0)
    let states = try await db.readAsync { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM rssEpisodeState") }
    #expect(states == 0)
  }

  @Test func pendingAlertForAnAlreadyArchivedEpisodeIsSuppressedNotDeferred() async throws {
    let db = try AppDatabase.inMemory()
    let feed = try await RSSFeedStore(database: db).subscribe(
      feedURL: URL(string: "https://example.org/late")!, title: "Late", author: nil,
      synopsis: nil, artworkURL: nil, subscribedAt: Date())
    let published = Date()
    try await db.writeAsync { connection in
      var episode = RSSEpisodeRecord(
        feedId: feed, identityKey: "late", title: "Late", enclosureURL: "https://example.org/late.mp3",
        enclosureType: "audio/mpeg", publishedAt: published, durationSeconds: 300, lastSeenGeneration: 0)
      try episode.insert(connection)
      try connection.execute(
        sql: "INSERT INTO rssNotificationFeedBaseline (feedId, establishedAt) VALUES (?, ?)",
        arguments: [feed, published.addingTimeInterval(-3600)])
    }
    let store = EpisodeArchiveStore(database: db)
    let id = try #require(ListeningIdentity.rssEpisode(feedID: feed, episodeID: "late"))
    #expect(try await store.set([id], archived: true).count == 1)
    // The ledger row arrives after the archive, so the archive write could not suppress it.
    try await db.writeAsync { connection in
      try connection.execute(
        sql: """
          INSERT INTO rssEpisodeNotificationLedger (feedId, identityKey, disposition, firstSeenAt)
          VALUES (?, 'late', 'pending', ?)
          """, arguments: [feed, published])
    }
    let ledger = RSSNotificationLedgerStore(database: db)
    #expect(try await ledger.eligibleCandidates(globalEnabled: true, now: published, limit: 8).isEmpty)
    _ = try await store.set([id], archived: false)
    #expect(try await ledger.eligibleCandidates(globalEnabled: true, now: published, limit: 8).isEmpty)
    let disposition = try await db.readAsync {
      try String.fetchOne($0, sql: "SELECT disposition FROM rssEpisodeNotificationLedger WHERE identityKey = 'late'")
    }
    #expect(disposition == "suppressedIneligible")
  }

  @Test func identityResolvesThroughAlternateKeyAndSkipsAmbiguousMatches() async throws {
    let db = try AppDatabase.inMemory()
    let feed = try await RSSFeedStore(database: db).subscribe(
      feedURL: URL(string: "https://example.org/alias")!, title: "Alias", author: nil,
      synopsis: nil, artworkURL: nil, subscribedAt: Date())
    try await db.writeAsync { connection in
      for (key, alternate) in [("guid-a", "url-a"), ("guid-b", "shared"), ("shared", nil)] {
        var episode = RSSEpisodeRecord(
          feedId: feed, identityKey: key, alternateIdentityKey: alternate, title: key,
          enclosureURL: "https://example.org/\(key).mp3", lastSeenGeneration: 0)
        try episode.insert(connection)
      }
    }
    let store = EpisodeArchiveStore(database: db)
    let alias = try #require(ListeningIdentity.rssEpisode(feedID: feed, episodeID: "url-a"))
    let primary = try #require(ListeningIdentity.rssEpisode(feedID: feed, episodeID: "guid-a"))
    let ambiguous = try #require(ListeningIdentity.rssEpisode(feedID: feed, episodeID: "shared"))
    let change = try await store.set([alias, primary, ambiguous], archived: true)
    // Two spellings of one episode archive it once; a key naming two rows changes neither.
    #expect(change.count == 1)
    #expect(change.skipped == 2)
    var rows = store.observe().makeAsyncIterator()
    #expect(await rows.next()?.map(\.title) == ["guid-a"])
  }
}
