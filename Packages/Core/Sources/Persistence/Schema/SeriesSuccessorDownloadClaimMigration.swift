import GRDB

/// v113: the books the next-in-series download has requested, one row per account and successor.
///
/// A claim is written when a successor is requested (or when it can never be), and when the listener
/// removes any book, and is never removed, so a book the listener deleted or the storage limit evicted is not fetched again. The
/// account foreign key is what account removal discovers.
enum SeriesSuccessorDownloadClaimMigration {
  static func migrate(_ db: Database) throws {
    try db.create(table: "seriesSuccessorDownloadClaim") { t in
      t.belongsTo("account", onDelete: .cascade).notNull()
      t.column("serverItemId", .text).notNull()
      t.column("baseServerItemId", .text).notNull()
      t.column("claimedAt", .datetime).notNull()
      t.primaryKey(["accountId", "serverItemId"])
    }
  }
}
