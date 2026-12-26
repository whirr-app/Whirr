import GRDB

/// v128: `podcastEpisode` stores the search text that `DefaultSearchReading` used to recompute
/// for every episode on every query, and `episodeSearch_au` stops re-indexing unchanged rows.
///
/// - **Stored text.** The folded (`searchFold`) and canonical (`searchCanonical`) forms of the
///   title, the subtitle and the plain-text (`searchPlainText`) description. Search matches against
///   these columns, so `searchCanonical`, like `searchFold` and `searchPlainText`, is now a frozen
///   expression: changing what it returns needs a migration that recomputes the columns.
/// - **Triggers keep them current.** One on insert, and one per field on update, guarded so a
///   rewrite of unchanged text recomputes nothing. Each is a nested `UPDATE` of the search columns
///   alone. It fires no `UPDATE OF` trigger here, and `episodeSearch_au`'s guard ignores it.
/// - **Order matters.** The guarded `episodeSearch_au` goes in first: an unguarded one would
///   re-index every episode during the backfill's own `UPDATE`.
///
/// `episodeSearch_au`'s body is the `v83` one unchanged (`episodeSearchPlainTextTriggerSQL`). Its
/// `'delete'` must fold exactly what the insert folded, from the raw columns, or the
/// external-content index is corrupted; only the `WHEN` is new. `softDeleted` is in the guard
/// because this trigger also drops a soft-deleted row and re-indexes a revived one, as
/// `itemSearch_au` does since `v64`.
///
/// The record types do not declare these columns, so a record write never touches them.
enum EpisodeSearchTextMigration {
  static func migrate(_ db: Database) throws {
    try db.execute(sql: "DROP TRIGGER episodeSearch_au")
    try db.execute(
      sql: """
        CREATE TRIGGER episodeSearch_au AFTER UPDATE ON podcastEpisode
        WHEN old.softDeleted IS NOT new.softDeleted
          OR old.title IS NOT new.title
          OR old.subtitle IS NOT new.subtitle
          OR old.episodeDescription IS NOT new.episodeDescription
        BEGIN
          INSERT INTO episodeSearch(episodeSearch, rowid, title, subtitle, episodeDescription)
          SELECT 'delete', old.id, searchFold(old.title), searchFold(old.subtitle),
            searchFold(searchPlainText(old.episodeDescription))
          WHERE old.softDeleted = 0;
          INSERT INTO episodeSearch(rowid, title, subtitle, episodeDescription)
          SELECT new.id, searchFold(new.title), searchFold(new.subtitle),
            searchFold(searchPlainText(new.episodeDescription))
          WHERE new.softDeleted = 0;
        END
        """)
    for column in [
      "searchTitleFolded", "searchTitleCanonical", "searchSubtitleFolded", "searchSubtitleCanonical",
      "searchDescriptionFolded", "searchDescriptionCanonical",
    ] {
      try db.execute(sql: "ALTER TABLE podcastEpisode ADD COLUMN \(column) TEXT")
    }
    try db.execute(
      sql: """
        CREATE TRIGGER podcastEpisodeSearchText_ai AFTER INSERT ON podcastEpisode BEGIN
          UPDATE podcastEpisode SET
            searchTitleFolded = searchFold(new.title),
            searchTitleCanonical = searchCanonical(new.title),
            searchSubtitleFolded = searchFold(new.subtitle),
            searchSubtitleCanonical = searchCanonical(new.subtitle),
            searchDescriptionFolded = searchFold(searchPlainText(new.episodeDescription)),
            searchDescriptionCanonical = searchCanonical(searchPlainText(new.episodeDescription))
          WHERE id = new.id;
        END
        """)
    try db.execute(
      sql: """
        CREATE TRIGGER podcastEpisodeSearchTitle_au AFTER UPDATE OF title ON podcastEpisode
        WHEN old.title IS NOT new.title
        BEGIN
          UPDATE podcastEpisode SET
            searchTitleFolded = searchFold(new.title),
            searchTitleCanonical = searchCanonical(new.title)
          WHERE id = new.id;
        END
        """)
    try db.execute(
      sql: """
        CREATE TRIGGER podcastEpisodeSearchSubtitle_au AFTER UPDATE OF subtitle ON podcastEpisode
        WHEN old.subtitle IS NOT new.subtitle
        BEGIN
          UPDATE podcastEpisode SET
            searchSubtitleFolded = searchFold(new.subtitle),
            searchSubtitleCanonical = searchCanonical(new.subtitle)
          WHERE id = new.id;
        END
        """)
    try db.execute(
      sql: """
        CREATE TRIGGER podcastEpisodeSearchDescription_au AFTER UPDATE OF episodeDescription
        ON podcastEpisode
        WHEN old.episodeDescription IS NOT new.episodeDescription
        BEGIN
          UPDATE podcastEpisode SET
            searchDescriptionFolded = searchFold(searchPlainText(new.episodeDescription)),
            searchDescriptionCanonical = searchCanonical(searchPlainText(new.episodeDescription))
          WHERE id = new.id;
        END
        """)
    try db.execute(
      sql: """
        UPDATE podcastEpisode SET
          searchTitleFolded = searchFold(title),
          searchTitleCanonical = searchCanonical(title),
          searchSubtitleFolded = searchFold(subtitle),
          searchSubtitleCanonical = searchCanonical(subtitle),
          searchDescriptionFolded = searchFold(searchPlainText(episodeDescription)),
          searchDescriptionCanonical = searchCanonical(searchPlainText(episodeDescription))
        """)
  }
}
