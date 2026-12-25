import GRDB

/// v117: `adSkipEpisode.failureCount`, the failures recorded under the row's transcriber, so a
/// failed episode is retried after a back-off rather than only under a new transcriber
/// (`FailureRetry`). Existing rows start at 0, which makes a row that has already failed due for
/// its first retry at once.
enum AdSkipFailureCountMigration {
  static func migrate(_ db: Database) throws {
    try db.alter(table: "adSkipEpisode") { t in
      t.add(column: "failureCount", .integer).notNull().defaults(to: 0)
    }
  }
}
