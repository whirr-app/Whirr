import Foundation
import GRDB
import Testing

@testable import Persistence

/// `v129`: `item` stores the folded and canonical search text of its title, author, series and
/// narrator, kept current by triggers, so book search stops refolding every row on every query.
@Suite struct ItemSearchTextMigrationTests {
  @Test func v129BackfillsTheStoredTextOfExistingItems() throws {
    let queue = try Self.queue()
    try SchemaV1.migrator().migrate(queue, upTo: "v128")
    let bookId = try queue.write { db in try Self.seedBook(db) }

    try SchemaV1.migrator().migrate(queue)

    let stored = try Self.stored(queue, bookId)
    #expect(stored == (try Self.expected(queue, bookId)))
    #expect(stored[2]?.contains("zoe") == true)
    #expect(stored[6] == nil && stored[7] == nil)
  }

  @Test func anInsertedItemStoresItsSearchText() throws {
    let queue = try Self.queue()
    try SchemaV1.migrator().migrate(queue)
    let bookId = try queue.write { db in try Self.seedBook(db) }

    #expect(try Self.stored(queue, bookId) == (try Self.expected(queue, bookId)))
  }

  @Test func editingAFieldRefreshesItsStoredText() throws {
    let queue = try Self.queue()
    try SchemaV1.migrator().migrate(queue)
    let bookId = try queue.write { db in try Self.seedBook(db) }

    for (assignment, value) in [
      ("title = ?", "Déjà Vu"), ("author = ?", "Ursula K. Le Guin"), ("seriesName = ?", "Earthsea"),
      ("narratorName = ?", "Señor Reader"),
    ] {
      try Self.update(queue, bookId, assignment, [value])
      #expect(try Self.stored(queue, bookId) == (try Self.expected(queue, bookId)), "\(assignment)")
    }
    try Self.update(queue, bookId, "seriesName = NULL")
    #expect(try Self.stored(queue, bookId) == (try Self.expected(queue, bookId)))
    #expect(try Self.stored(queue, bookId)[4] == nil)
  }

  /// Search reads the stored text. A mid-word fragment, which only the stored-text `LIKE` path can
  /// match (the FTS index matches whole tokens and their prefixes), finds the book by its current
  /// series and no longer by its old one.
  @Test func searchFindsABookByItsEditedStoredText() async throws {
    let database = try AppDatabase.inMemory()
    let bookId = try await database.writeAsync { db in try Self.seedBook(db) }
    let reading = DefaultSearchReading(database: database)
    func titles(_ query: String) async throws -> [String] {
      try await reading.searchItems(
        query: query, libraryIDs: nil, filters: .unfiltered, limit: 25, offset: 0, indexOnly: false
      ).rows.map(\.entityID)
    }
    let before = try await titles("ociet")
    #expect(before.count == 1)

    try await database.writeAsync { db in
      try db.execute(sql: "UPDATE item SET seriesName = 'Earthsea' WHERE id = ?", arguments: [bookId])
    }
    #expect(try await titles("ociet").isEmpty)
    #expect(try await titles("arthse") == before)
  }
}
