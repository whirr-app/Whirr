import Foundation
import GRDB
import TestSupport

@testable import Persistence

/// The database, seed item and stored-text probes `ItemSearchTextMigrationTests` share.
extension ItemSearchTextMigrationTests {
  static let fields = ["title", "author", "seriesName", "narratorName"]

  static func queue() throws -> DatabaseQueue {
    var configuration = Configuration()
    configuration.prepareDatabase { db in
      try db.execute(sql: "PRAGMA foreign_keys = ON")
      SchemaV1.registerSearchFunctions(db)
    }
    return try DatabaseQueue(configuration: configuration)
  }

  static func seedBook(_ db: Database, serverItemId: String = "book-1") throws -> Int64 {
    // Raw SQL: the seed runs against schemas migrated part way, before later account columns.
    if try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM account") == 0 {
      try db.execute(
        sql: """
          INSERT INTO account (clientUUID, serverBaseURL, serverUserId, serverVersion)
          VALUES (?, 'https://example.com', 'user-1', '2.35.1')
          """,
        arguments: [UUID().uuidString])
      var library = LibraryRecord(
        accountId: db.lastInsertedRowID, serverLibraryId: "lib-1", mediaType: "book", name: "Books")
      try library.insert(db)
    }
    let accountId = try Int64.fetchOne(db, sql: "SELECT id FROM account")!
    let libraryId = try Int64.fetchOne(db, sql: "SELECT id FROM library")!
    let book = ItemRecord(
      accountId: accountId, libraryId: libraryId, serverItemId: serverItemId, mediaKind: "book",
      title: "Jean-Luc's Night", sortTitle: "jean-luc's night", author: "Zoë O'Brian", numAudioFiles: 1,
      ebookFormat: nil, seriesName: "Café Society #2", narratorName: nil)
    return try PersistenceFixtures.insertItem(book, inOlderSchema: db)
  }

  /// Each field's stored folded and canonical text, in `fields` order.
  static func stored(_ queue: DatabaseQueue, _ id: Int64) throws -> [String?] {
    let columns = fields.flatMap { field in
      let name = field.prefix(1).uppercased() + field.dropFirst()
      return ["search\(name)Folded", "search\(name)Canonical"]
    }
    return try queue.read { db in
      let row = try Row.fetchOne(
        db, sql: "SELECT \(columns.joined(separator: ", ")) FROM item WHERE id = ?", arguments: [id])!
      return (0..<columns.count).map { row[$0] as String? }
    }
  }

  /// What the search query computed per row before `v129`, from the row's current raw columns.
  static func expected(_ queue: DatabaseQueue, _ id: Int64) throws -> [String?] {
    let raw = try queue.read { db in
      let row = try Row.fetchOne(
        db, sql: "SELECT \(fields.joined(separator: ", ")) FROM item WHERE id = ?", arguments: [id])!
      return (0..<fields.count).map { row[$0] as String? }
    }
    return raw.flatMap {
      [$0.map(SearchQueryNormalizer.normalize), $0.map(SearchQueryNormalizer.canonicalize)]
    }
  }

  static func update(
    _ queue: DatabaseQueue, _ id: Int64, _ assignments: String, _ arguments: StatementArguments = []
  ) throws {
    try queue.write { db in
      try db.execute(sql: "UPDATE item SET \(assignments) WHERE id = ?", arguments: arguments + [id])
    }
  }
}
