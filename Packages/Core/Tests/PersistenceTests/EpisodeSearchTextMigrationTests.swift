import Foundation
import GRDB
import Testing

@testable import Persistence

/// `v128`: `podcastEpisode` stores the folded and canonical search text of its title, subtitle and
/// plain-text description, kept current by triggers, and `episodeSearch_au` re-indexes only when
/// indexed text or `softDeleted` changes. Search reads the stored text instead of re-parsing every
/// description on every query.
@Suite struct EpisodeSearchTextMigrationTests {
  @Test func v128BackfillsTheStoredTextOfExistingEpisodes() throws {
    let queue = try Self.queue()
    try SchemaV1.migrator().migrate(queue, upTo: "v127")
    let episodeId = try queue.write { db in try Self.seedEpisode(db) }

    try SchemaV1.migrator().migrate(queue)

    let stored = try Self.stored(queue, episodeId)
    #expect(stored == (try Self.expected(queue, episodeId)))
    #expect(stored.descriptionFolded?.contains("href") == false)
    #expect(stored.descriptionFolded?.contains("quill") == true)
    #expect(try Self.indexedRowIDs(queue, matching: "quill") == [episodeId])
    try Self.checkIndexIntegrity(queue)
  }

  @Test func anInsertedEpisodeStoresItsSearchText() throws {
    let queue = try Self.queue()
    try SchemaV1.migrator().migrate(queue)
    let episodeId = try queue.write { db in try Self.seedEpisode(db) }

    #expect(try Self.stored(queue, episodeId) == (try Self.expected(queue, episodeId)))
  }

  @Test func editingAnIndexedFieldRefreshesOnlyThatFieldsStoredText() throws {
    let queue = try Self.queue()
    try SchemaV1.migrator().migrate(queue)
    let episodeId = try queue.write { db in try Self.seedEpisode(db) }

    try Self.update(queue, episodeId, "episodeDescription = ?", ["<p>New guest: <em>Ola Vance</em></p>"])
    #expect(try Self.stored(queue, episodeId) == (try Self.expected(queue, episodeId)))
    #expect(try Self.indexedRowIDs(queue, matching: "vance") == [episodeId])
    #expect(try Self.indexedRowIDs(queue, matching: "quill").isEmpty)

    try Self.update(queue, episodeId, "title = ?", ["Déjà Vu"])
    #expect(try Self.stored(queue, episodeId) == (try Self.expected(queue, episodeId)))
    #expect(try Self.indexedRowIDs(queue, matching: "deja") == [episodeId])

    try Self.update(queue, episodeId, "subtitle = NULL")
    #expect(try Self.stored(queue, episodeId) == (try Self.expected(queue, episodeId)))
    #expect(try Self.stored(queue, episodeId).subtitleFolded == nil)
    try Self.checkIndexIntegrity(queue)
  }

  /// Every podcast refresh rewrites every episode row. A rewrite that changes no indexed text must
  /// leave the FTS index exactly as it was, and a later real edit must still delete cleanly.
  @Test func aRewriteThatChangesNoIndexedTextLeavesTheIndexUntouched() throws {
    let queue = try Self.queue()
    try SchemaV1.migrator().migrate(queue)
    let episodeId = try queue.write { db in try Self.seedEpisode(db) }
    let before = try Self.indexBlocks(queue)

    try Self.update(queue, episodeId, "lastSeenGeneration = lastSeenGeneration + 1")
    try Self.update(
      queue, episodeId, "title = title, subtitle = subtitle, episodeDescription = episodeDescription")

    #expect(try Self.indexBlocks(queue) == before)
    try Self.update(queue, episodeId, "title = ?", ["Another Night"])
    #expect(try Self.indexedRowIDs(queue, matching: "another") == [episodeId])
    #expect(try Self.indexedRowIDs(queue, matching: "jean").isEmpty)
    try Self.checkIndexIntegrity(queue)
  }

  @Test func softDeleteAndRestoreKeepTheIndexConsistent() throws {
    let queue = try Self.queue()
    try SchemaV1.migrator().migrate(queue)
    let episodeId = try queue.write { db in try Self.seedEpisode(db) }
    let alwaysDeleted = try queue.write { db in try Self.seedEpisode(db, serverEpisodeId: "ep-2") }
    try Self.update(queue, alwaysDeleted, "softDeleted = 1")

    try Self.update(queue, episodeId, "softDeleted = 1")
    #expect(try Self.indexedRowIDs(queue, matching: "quill").isEmpty)
    try Self.update(queue, alwaysDeleted, "episodeDescription = ?, lastSeenGeneration = 9", ["<p>Quill again</p>"])
    try Self.update(queue, episodeId, "softDeleted = 0")
    #expect(try Self.indexedRowIDs(queue, matching: "quill") == [episodeId])
    #expect(try Self.stored(queue, alwaysDeleted) == (try Self.expected(queue, alwaysDeleted)))

    try queue.write { db in try db.execute(sql: "DELETE FROM podcastEpisode") }
    #expect(try Self.indexedRowIDs(queue, matching: "quill").isEmpty)
    try Self.checkIndexIntegrity(queue)
  }
}
