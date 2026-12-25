import Foundation
import GRDB
import Testing

@testable import Persistence

/// `v116`: `rssEpisodeSearch` is built from existing rows and kept in step by triggers.
@Suite struct RSSEpisodeSearchMigrationTests {
  private static func queue(upTo version: String? = nil) throws -> DatabaseQueue {
    var configuration = Configuration()
    configuration.prepareDatabase { db in
      try db.execute(sql: "PRAGMA foreign_keys = ON")
      SchemaV1.registerSearchFunctions(db)
    }
    let queue = try DatabaseQueue(configuration: configuration)
    if let version {
      try SchemaV1.migrator().migrate(queue, upTo: version)
    } else {
      try SchemaV1.migrator().migrate(queue)
    }
    return queue
  }

  private static func hits(_ queue: DatabaseQueue, _ term: String) throws -> [Int64] {
    try queue.read { db in
      try Int64.fetchAll(
        db,
        sql: "SELECT rowid FROM rssEpisodeSearch WHERE rssEpisodeSearch MATCH ? ORDER BY rowid",
        arguments: ["\"\(term)\"*"])
    }
  }

  private static func insertEpisode(
    _ db: Database, id: Int64, title: String?, synopsisLine: String? = nil
  ) throws {
    try db.execute(
      sql: """
        INSERT INTO rssEpisode
          (id, feedId, identityKey, title, synopsisLine, enclosureURL, lastSeenGeneration)
        VALUES (?, 1, ?, ?, ?, 'https://audio.example/a.mp3', 0)
        """,
      arguments: [id, "k\(id)", title, synopsisLine])
  }

  private static func insertFeed(_ db: Database) throws {
    try db.execute(
      sql: "INSERT INTO rssFeed (id, feedURL, subscribedAt) VALUES (1, 'https://f.example/a.xml', ?)",
      arguments: [Date()])
  }

  @Test func existingRowsAreIndexedFolded() throws {
    let queue = try Self.queue(upTo: "v115")
    try queue.write { db in
      try Self.insertFeed(db)
      try Self.insertEpisode(db, id: 1, title: "Zoë in Paris", synopsisLine: "Eiffel")
      try Self.insertEpisode(db, id: 2, title: nil, synopsisLine: nil)
    }
    try SchemaV1.migrator().migrate(queue)

    #expect(try Self.hits(queue, "zoe") == [1])
    #expect(try Self.hits(queue, "eif") == [1])
    #expect(try Self.hits(queue, "paris") == [1])
  }

  @Test func insertUpdateAndDeleteKeepTheIndexInSync() throws {
    let queue = try Self.queue()
    try queue.write { db in
      try Self.insertFeed(db)
      try Self.insertEpisode(db, id: 1, title: "Rocket", synopsisLine: "Launch")
    }
    #expect(try Self.hits(queue, "rocket") == [1])

    try queue.write { db in
      try db.execute(sql: "UPDATE rssEpisode SET title = 'Comet' WHERE id = 1")
    }
    #expect(try Self.hits(queue, "rocket").isEmpty)
    #expect(try Self.hits(queue, "comet") == [1])
    #expect(try Self.hits(queue, "launch") == [1])

    // An unrelated column rewrite must not disturb the index.
    try queue.write { db in
      try db.execute(sql: "UPDATE rssEpisode SET lastSeenGeneration = 5 WHERE id = 1")
    }
    #expect(try Self.hits(queue, "comet") == [1])

    try queue.write { db in
      try db.execute(sql: "UPDATE rssEpisode SET title = NULL, synopsisLine = NULL WHERE id = 1")
    }
    #expect(try Self.hits(queue, "comet").isEmpty)

    try queue.write { db in
      try db.execute(sql: "UPDATE rssEpisode SET title = 'Again' WHERE id = 1")
      try db.execute(sql: "DELETE FROM rssEpisode WHERE id = 1")
    }
    #expect(try Self.hits(queue, "again").isEmpty)
  }

  @Test func deletingAFeedCascadesIntoTheIndex() throws {
    let queue = try Self.queue()
    try queue.write { db in
      try Self.insertFeed(db)
      try Self.insertEpisode(db, id: 1, title: "Rocket")
      try db.execute(sql: "DELETE FROM rssFeed WHERE id = 1")
    }
    #expect(try Self.hits(queue, "rocket").isEmpty)
    try queue.write { db in
      try db.execute(
        sql: "INSERT INTO rssEpisodeSearch(rssEpisodeSearch) VALUES ('integrity-check')")
    }
  }
}
