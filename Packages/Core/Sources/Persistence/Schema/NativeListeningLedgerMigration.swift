import GRDB

/// v110: the native listening ledger.
///
/// One row is the seconds heard on one device calendar day of one followed show, keyed by the
/// feed fingerprint rather than the `rssFeed` row, so unfollowing keeps the listening and following
/// again continues it. The title and author copies name a show that is no longer followed.
///
/// Device-owned: no foreign key to `account` (so `AccountRemover` leaves it alone) or
/// to `rssFeed`. No cloud trigger or backup reader names the table (SECURITY.md rule 23).
enum NativeListeningLedgerMigration {
  static func migrate(_ db: Database) throws {
    try db.create(table: "nativeListeningDay") { t in
      t.column("dayKey", .text).notNull()
      t.column("feedFingerprint", .text).notNull()
      t.column("seconds", .double).notNull().check { $0 > 0 }
      t.column("lastCreditedAt", .datetime).notNull()
      t.column("showTitle", .text)
      t.column("showAuthor", .text)
      t.primaryKey(["dayKey", "feedFingerprint"])
    }
    try db.create(
      index: "index_nativeListeningDay_on_feedFingerprint", on: "nativeListeningDay",
      columns: ["feedFingerprint"])
  }
}
