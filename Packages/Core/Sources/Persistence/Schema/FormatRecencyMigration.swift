import GRDB

/// v111: which format this device last used for a book.
///
/// - `mediaProgress.lastListenedAt` is when the row's audio was last listened to: a playback tick
///   here that listened, or an applied server audio change at the row's server time,
///   never a pause, a seek here or a reset.
/// - `mediaProgress.lastReadAt` is when the reading fraction last moved: this device's reader, or
///   an applied server ebook change.
///
/// Device-only recency, never a conflict-resolution input and never uploaded or exported. Existing
/// rows start `NULL`, so nothing is offered until a book is listened to after the upgrade.
enum FormatRecencyMigration {
  static func migrate(_ db: Database) throws {
    try db.alter(table: "mediaProgress") { t in
      t.add(column: "lastListenedAt", .datetime)
      t.add(column: "lastReadAt", .datetime)
    }
  }
}
