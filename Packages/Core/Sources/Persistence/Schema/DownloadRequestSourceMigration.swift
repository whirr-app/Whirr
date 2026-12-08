import GRDB

/// v108: which automatic requester created a download row (`DownloadRequestSource`), so the
/// Downloads screen can say why something downloaded. Null for a download by hand and for every
/// row created before this migration; podcast auto-download rows are told apart by `origin`.
enum DownloadRequestSourceMigration {
  static func migrate(_ db: Database) throws {
    for table in ["download", "rssDownload"] {
      try db.alter(table: table) { t in
        t.add(column: "requestSource", .text)
      }
    }
  }
}
