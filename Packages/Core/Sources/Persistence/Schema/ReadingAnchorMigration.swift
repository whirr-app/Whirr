import GRDB

/// v112: the first block on screen when the reading position was saved.
///
/// `mediaProgress.readingAnchorJSON` is a `ReadingAnchor`: a CSS selector into the publication,
/// tagged with the position it was taken with. Device-only, like v111's recency: never uploaded,
/// synced or exported, and cleared wherever `readingPositionJSON` is.
enum ReadingAnchorMigration {
  static func migrate(_ db: Database) throws {
    try db.alter(table: "mediaProgress") { t in
      t.add(column: "readingAnchorJSON", .text)
    }
  }
}
