import GRDB

enum RecentlyPlayedMigration {
  static func migrate(_ db: Database) throws {
    try db.create(table: "rssRecentlyPlayed") { t in
      t.column("episodeId", .integer).primaryKey().references("rssEpisode", onDelete: .cascade)
      t.column("heardAt", .datetime).notNull().indexed()
    }
    try db.create(table: "podcastRecentlyPlayed") { t in
      t.column("episodeId", .integer).primaryKey().references("podcastEpisode", onDelete: .cascade)
      t.column("accountId", .integer).notNull().references("account", onDelete: .cascade)
      t.column("heardAt", .datetime).notNull().indexed()
    }
  }
}
