import GRDB

/// v115: what a feed declares about itself and its episodes, and the show page's per-show sort.
///
/// `rssFeed.showType` is the channel's `itunes:type` (`episodic`, `serial`) and `websiteURL` its
/// RSS `<link>`; `rssEpisode.episodeType` is `itunes:episodeType` (`full`, `trailer`, `bonus`) and
/// `linkURL` the item's `<link>`. All four are nullable and unbackfilled; clearing the feed
/// validators makes every followed feed's next refresh a full fetch, so stored rows fill in.
///
/// `rssFeedSettings.episodeSortOrder` is the one choice the listener makes: NULL means the show's
/// default (oldest first for a serial show, newest first otherwise). The cloud dirty-log trigger
/// on `rssFeedSettings` is not column-listed, so it needs no recreation.
enum RSSShowTypeAndLinkMigration {
  static func migrate(_ db: Database) throws {
    try db.alter(table: "rssFeed") { t in
      t.add(column: "showType", .text)
      t.add(column: "websiteURL", .text)
    }
    try db.alter(table: "rssEpisode") { t in
      t.add(column: "episodeType", .text)
      t.add(column: "linkURL", .text)
    }
    try db.execute(
      sql: """
        ALTER TABLE rssFeedSettings
        ADD COLUMN episodeSortOrder TEXT
        CHECK (episodeSortOrder IS NULL OR episodeSortOrder IN ('newestFirst', 'oldestFirst'))
        """)
    try db.execute(sql: "UPDATE rssFeed SET etag = NULL, lastModified = NULL")
  }
}
