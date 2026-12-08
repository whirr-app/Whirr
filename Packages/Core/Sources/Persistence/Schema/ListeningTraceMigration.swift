import GRDB

/// v109: sleep rewind's clock-time listening trace.
///
/// One row is a wall-clock `recordedAt` and the book position heard then. Rows of one `runId` are
/// continuous playback, so a position between two of them can be interpolated. A run's last row
/// carries `closing`: `break` when playback jumped and carried straight on in a new run, `stop`
/// when it ended there. A run with no closing row was cut short by the process ending; its last
/// row is its end.
///
/// The rows cascade with their account and item, so neither sign-out nor an inferred item
/// deletion needs code of its own; a library refresh upserts item rows in place and keeps them.
/// Device-only: no backup reader or cloud trigger names this table. It is in iOS device backups
/// with the rest of the database.
enum ListeningTraceMigration {
  static func migrate(_ db: Database) throws {
    try db.create(table: "listeningTrace") { t in
      t.autoIncrementedPrimaryKey("id")
      t.belongsTo("account", onDelete: .cascade).notNull()
      t.belongsTo("item", onDelete: .cascade).notNull()
      t.column("recordedAt", .datetime).notNull()
      t.column("position", .double).notNull()
      t.column("runId", .integer).notNull()
      t.column("closing", .text)
      t.check(sql: "closing IS NULL OR closing IN ('break', 'stop')")
    }
    try db.create(
      index: "index_listeningTrace_on_account_item_recordedAt", on: "listeningTrace",
      columns: ["accountId", "itemId", "recordedAt"])
  }
}
