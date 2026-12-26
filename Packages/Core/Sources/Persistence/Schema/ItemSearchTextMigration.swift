import GRDB

/// v129: `item` stores the search text that `DefaultSearchReading` recomputed for every book on
/// every query: the folded (`searchFold`) and canonical (`searchCanonical`) forms of the title,
/// author, series and narrator. It is `v128`'s mechanism (`EpisodeSearchTextMigration`) applied to
/// books, under the same constraints.
///
/// - **Triggers keep the columns current.** One on insert, and one per field on update, guarded so a
///   rewrite of unchanged text recomputes nothing. Each is a nested `UPDATE` of the search columns
///   alone, which `itemSearch_au`'s guard (since `v64`) already ignores.
/// - **Frozen expressions.** Both functions' output is stored, so changing either needs a
///   migration that recomputes these columns.
///
/// `ItemRecord` does not declare these columns, so a record write never touches them.
enum ItemSearchTextMigration {
  /// Each searched `item` column, with the stem of its two stored columns.
  private static let fields: [(column: String, stem: String)] = [
    ("title", "searchTitle"), ("author", "searchAuthor"), ("seriesName", "searchSeriesName"),
    ("narratorName", "searchNarratorName"),
  ]

  static func migrate(_ db: Database) throws {
    for field in fields {
      try db.execute(sql: "ALTER TABLE item ADD COLUMN \(field.stem)Folded TEXT")
      try db.execute(sql: "ALTER TABLE item ADD COLUMN \(field.stem)Canonical TEXT")
    }
    try db.execute(
      sql: """
        CREATE TRIGGER itemSearchText_ai AFTER INSERT ON item BEGIN
          UPDATE item SET \(assignments(fields, from: "new."))
          WHERE id = new.id;
        END
        """)
    for field in fields {
      let name = field.stem.dropFirst("search".count)
      try db.execute(
        sql: """
          CREATE TRIGGER itemSearchText\(name)_au AFTER UPDATE OF \(field.column) ON item
          WHEN old.\(field.column) IS NOT new.\(field.column)
          BEGIN
            UPDATE item SET \(assignments([field], from: "new."))
            WHERE id = new.id;
          END
          """)
    }
    try db.execute(sql: "UPDATE item SET \(assignments(fields, from: ""))")
  }

  private static func assignments(_ fields: [(column: String, stem: String)], from prefix: String) -> String {
    fields.map { field in
      "\(field.stem)Folded = searchFold(\(prefix)\(field.column)), "
        + "\(field.stem)Canonical = searchCanonical(\(prefix)\(field.column))"
    }.joined(separator: ", ")
  }
}
