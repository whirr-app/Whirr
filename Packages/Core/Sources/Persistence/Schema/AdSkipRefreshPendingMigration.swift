import GRDB

/// v123: `adSkipEpisode.refreshPending`, set while an analysed episode has windows its transcript
/// does not cover yet, so the player can offer Check Now for them after a relaunch, before the
/// worker has planned anything. Existing rows start false; the worker finds their gaps again.
enum AdSkipRefreshPendingMigration {
  static func migrate(_ db: Database) throws {
    try db.alter(table: "adSkipEpisode") { t in
      t.add(column: "refreshPending", .boolean).notNull().defaults(to: false)
    }
  }
}
