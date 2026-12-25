import GRDB

/// v116: the full-text index behind the podcasts-only mode's episode search.
///
/// `rssEpisodeSearch` is built as `itemSearch`/`episodeSearch` are (`SchemaV1.createSearchIndex`):
/// external-content over `rssEpisode` (`id` is the rowid), holding `searchFold`-folded `title` and
/// `synopsisLine`, kept in step by `AFTER INSERT/UPDATE/DELETE` triggers. `rssEpisode` has no
/// `softDeleted`, so every row is indexed. The update trigger only fires when an indexed column
/// changes, because feed refreshes rewrite `rssEpisode` rows for unrelated columns.
///
/// There is no `rssFeedSearch`: show search stayed near 1 ms under the `LIKE` scan, since a
/// library holds a few hundred feeds, not tens of thousands of episodes.
enum RSSEpisodeSearchMigration {
  static func migrate(_ db: Database) throws {
    try db.execute(
      sql: """
        CREATE VIRTUAL TABLE rssEpisodeSearch USING fts5(
          title, synopsisLine,
          content='rssEpisode', content_rowid='id'
        )
        """)
    try db.execute(
      sql: """
        CREATE TRIGGER rssEpisodeSearch_ai AFTER INSERT ON rssEpisode BEGIN
          INSERT INTO rssEpisodeSearch(rowid, title, synopsisLine)
          VALUES (new.id, searchFold(new.title), searchFold(new.synopsisLine));
        END
        """)
    try db.execute(
      sql: """
        CREATE TRIGGER rssEpisodeSearch_ad AFTER DELETE ON rssEpisode BEGIN
          INSERT INTO rssEpisodeSearch(rssEpisodeSearch, rowid, title, synopsisLine)
          VALUES ('delete', old.id, searchFold(old.title), searchFold(old.synopsisLine));
        END
        """)
    try db.execute(
      sql: """
        CREATE TRIGGER rssEpisodeSearch_au AFTER UPDATE ON rssEpisode
        WHEN old.title IS NOT new.title OR old.synopsisLine IS NOT new.synopsisLine
        BEGIN
          INSERT INTO rssEpisodeSearch(rssEpisodeSearch, rowid, title, synopsisLine)
          VALUES ('delete', old.id, searchFold(old.title), searchFold(old.synopsisLine));
          INSERT INTO rssEpisodeSearch(rowid, title, synopsisLine)
          VALUES (new.id, searchFold(new.title), searchFold(new.synopsisLine));
        END
        """)
    try db.execute(
      sql: """
        INSERT INTO rssEpisodeSearch(rowid, title, synopsisLine)
        SELECT id, searchFold(title), searchFold(synopsisLine) FROM rssEpisode
        """)
  }
}
