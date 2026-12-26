import Foundation
import GRDB
import TestSupport

@testable import Persistence

/// The database, seed episode and index probes `EpisodeSearchTextMigrationTests` share.
extension EpisodeSearchTextMigrationTests {
  static let description =
    "<p>Interview with <a href=\"https://linkhost.example/div\">Mara Quill</a> &amp; Café friends.</p>"

  static func queue() throws -> DatabaseQueue {
    var configuration = Configuration()
    configuration.prepareDatabase { db in
      try db.execute(sql: "PRAGMA foreign_keys = ON")
      SchemaV1.registerSearchFunctions(db)
    }
    return try DatabaseQueue(configuration: configuration)
  }

  static func seedEpisode(_ db: Database, serverEpisodeId: String = "ep-1") throws -> Int64 {
    // Raw SQL: the seed runs against schemas migrated part way, before later account columns.
    if try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM account") == 0 {
      try db.execute(
        sql: """
          INSERT INTO account (clientUUID, serverBaseURL, serverUserId, serverVersion)
          VALUES (?, 'https://example.com', 'user-1', '2.35.1')
          """,
        arguments: [UUID().uuidString])
      var library = LibraryRecord(
        accountId: db.lastInsertedRowID, serverLibraryId: "lib-1", mediaType: "podcast", name: "Podcasts")
      try library.insert(db)
      let show = ItemRecord(
        accountId: library.accountId, libraryId: library.id!, serverItemId: "show-1", mediaKind: "podcast",
        title: "A Show", sortTitle: "a show")
      try PersistenceFixtures.insertItem(show, inOlderSchema: db)
    }
    let accountId = try Int64.fetchOne(db, sql: "SELECT id FROM account")!
    let showId = try Int64.fetchOne(db, sql: "SELECT id FROM item")!
    var episode = PodcastEpisodeRecord(
      accountId: accountId, itemId: showId, serverEpisodeId: serverEpisodeId, title: "Jean-Luc's Night",
      subtitle: "Part Ⅱ: the Señor", episodeDescription: description, lastSeenGeneration: 1)
    try episode.insert(db)
    return episode.id!
  }

  struct Stored: Equatable {
    var titleFolded: String?
    var titleCanonical: String?
    var subtitleFolded: String?
    var subtitleCanonical: String?
    var descriptionFolded: String?
    var descriptionCanonical: String?
  }

  static func stored(_ queue: DatabaseQueue, _ id: Int64) throws -> Stored {
    try queue.read { db in
      let row = try Row.fetchOne(
        db,
        sql: """
          SELECT searchTitleFolded, searchTitleCanonical, searchSubtitleFolded, searchSubtitleCanonical,
            searchDescriptionFolded, searchDescriptionCanonical
          FROM podcastEpisode WHERE id = ?
          """, arguments: [id])!
      return Stored(
        titleFolded: row[0], titleCanonical: row[1], subtitleFolded: row[2], subtitleCanonical: row[3],
        descriptionFolded: row[4], descriptionCanonical: row[5])
    }
  }

  /// What the search query computed per row before `v128`, from the row's current raw columns.
  static func expected(_ queue: DatabaseQueue, _ id: Int64) throws -> Stored {
    let (title, subtitle, description) = try queue.read { db in
      let row = try Row.fetchOne(
        db, sql: "SELECT title, subtitle, episodeDescription FROM podcastEpisode WHERE id = ?", arguments: [id])!
      return (row[0] as String?, row[1] as String?, row[2] as String?)
    }
    let plain = FeedHTML.plainText(description)
    return Stored(
      titleFolded: title.map(SearchQueryNormalizer.normalize),
      titleCanonical: title.map(SearchQueryNormalizer.canonicalize),
      subtitleFolded: subtitle.map(SearchQueryNormalizer.normalize),
      subtitleCanonical: subtitle.map(SearchQueryNormalizer.canonicalize),
      descriptionFolded: plain.map(SearchQueryNormalizer.normalize),
      descriptionCanonical: plain.map(SearchQueryNormalizer.canonicalize))
  }

  static func indexedRowIDs(_ queue: DatabaseQueue, matching term: String) throws -> [Int64] {
    try queue.read { db in
      try Int64.fetchAll(
        db, sql: "SELECT rowid FROM episodeSearch WHERE episodeSearch MATCH ? ORDER BY rowid", arguments: [term])
    }
  }

  /// The index's own blocks: any re-index, even of identical text, appends a segment.
  static func indexBlocks(_ queue: DatabaseQueue) throws -> [Data] {
    try queue.read { db in try Data.fetchAll(db, sql: "SELECT block FROM episodeSearch_data ORDER BY id") }
  }

  /// FTS5's structural check. Throws (`database disk image is malformed`) when a `'delete'` folded
  /// different text from the insert it undoes.
  static func checkIndexIntegrity(_ queue: DatabaseQueue) throws {
    try queue.write { db in
      try db.execute(sql: "INSERT INTO episodeSearch(episodeSearch) VALUES('integrity-check')")
    }
  }

  static func update(
    _ queue: DatabaseQueue, _ id: Int64, _ assignments: String, _ arguments: StatementArguments = []
  )
    throws
  {
    try queue.write { db in
      try db.execute(
        sql: "UPDATE podcastEpisode SET \(assignments) WHERE id = ?", arguments: arguments + [id])
    }
  }
}
