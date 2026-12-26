import Foundation
import GRDB

public struct ArchivedPodcastEpisode: Identifiable, Sendable, Equatable {
  public let id: ListeningIdentity
  public let title: String
  public let show: String
  public let publishedAt: Date?
  public let available: Bool
}

public struct EpisodeArchiveChange: Sendable {
  fileprivate struct Entry: Sendable {
    let row: Int64
    let revision: String
    let previous: Date?
  }
  fileprivate var entries: [Entry] = []
  public fileprivate(set) var downloadsToRemove: [ListeningIdentity] = []
  public var count: Int { entries.count }
  public fileprivate(set) var skipped = 0
}

/// All membership writes, including backup imports, share the notification transaction.
/// A cleared membership survives only to guard Undo against intervening writes.
public struct EpisodeArchiveStore: Sendable {
  private let database: AppDatabase
  public init(database: AppDatabase) { self.database = database }

  private static let session = UUID().uuidString

  /// A terminated process cannot offer Undo again. Preserve other windows in this process.
  public func discardAbandonedRestores() async throws {
    try await database.writeAsync { db in
      try db.execute(
        sql: "DELETE FROM rssEpisodeArchive WHERE archivedAt IS NULL AND revision NOT LIKE ?",
        arguments: [Self.session + "%"])
    }
  }

  public func observe() -> AsyncStream<[ArchivedPodcastEpisode]> {
    ObservationBridge.stream(
      in: database.dbWriter,
      observation: ValueObservation.tracking { db in
        try Row.fetchAll(
          db,
          sql: """
            SELECT e.feedId, e.identityKey, e.title, e.publishedAt, f.title AS show,
                   e.lastSeenGeneration = f.refreshGeneration AS available
            FROM rssEpisodeArchive a JOIN rssEpisode e ON e.id = a.episodeId
            JOIN rssFeed f ON f.id = e.feedId
            WHERE a.archivedAt IS NOT NULL
            ORDER BY a.archivedAt DESC, a.episodeId DESC
            """
        ).compactMap { row -> ArchivedPodcastEpisode? in
          guard let id = ListeningIdentity.rssEpisode(feedID: row["feedId"], episodeID: row["identityKey"]) else {
            return nil
          }
          return ArchivedPodcastEpisode(
            id: id, title: row["title"] ?? "Untitled episode",
            show: row["show"] ?? "Podcast", publishedAt: row["publishedAt"], available: row["available"])
        }
      }.removeDuplicates())
  }

  public func set(_ ids: Set<ListeningIdentity>, archived: Bool) async throws -> EpisodeArchiveChange {
    try await database.writeAsync { db in
      var result = EpisodeArchiveChange()
      var seen = Set<Int64>()
      let date = archived ? Date() : nil
      for id in ids {
        guard case .rssEpisode(let feed, let key) = id.source else { continue }
        let matches = try Row.fetchAll(
          db,
          sql: """
            SELECT e.id, e.identityKey, a.archivedAt,
                   EXISTS(SELECT 1 FROM rssDownload WHERE episodeId = e.id) AS hasDownload
            FROM rssEpisode e
            LEFT JOIN rssEpisodeArchive a ON a.episodeId = e.id
            WHERE (e.feedId = ? AND e.identityKey = ?) OR (e.feedId = ? AND e.alternateIdentityKey = ?) LIMIT 2
            """, arguments: [feed, key, feed, key])
        guard matches.count == 1 else { continue }
        let row: Int64 = matches[0]["id"]
        let previous: Date? = matches[0]["archivedAt"]
        guard seen.insert(row).inserted, (previous != nil) != archived else { continue }
        let revision = try Self.write(row, date: date, in: db)
        if archived, matches[0]["hasDownload"] as Bool,
          let canonical = ListeningIdentity.rssEpisode(feedID: feed, episodeID: matches[0]["identityKey"])
        {
          result.downloadsToRemove.append(canonical)
        }
        result.entries.append(.init(row: row, revision: revision, previous: previous))
      }
      result.skipped = ids.count - result.count
      return result
    }
  }

  public func undo(_ change: EpisodeArchiveChange) async throws -> EpisodeArchiveChange {
    try await database.writeAsync { db in
      var result = EpisodeArchiveChange()
      for entry in change.entries {
        guard
          let row = try Row.fetchOne(
            db,
            sql: """
              SELECT archivedAt FROM rssEpisodeArchive WHERE episodeId = ? AND revision = ?
              """, arguments: [entry.row, entry.revision])
        else { continue }
        let revision = try Self.write(entry.row, date: entry.previous, in: db)
        result.entries.append(.init(row: entry.row, revision: revision, previous: row["archivedAt"]))
      }
      result.skipped = change.count - result.count
      return result
    }
  }

  public func expire(_ change: EpisodeArchiveChange) async throws {
    try await database.writeAsync { db in
      for entry in change.entries where entry.previous != nil {
        try db.execute(
          sql: "DELETE FROM rssEpisodeArchive WHERE episodeId = ? AND revision = ? AND archivedAt IS NULL",
          arguments: [entry.row, entry.revision])
      }
    }
  }

  static func contains(_ row: Int64, in db: Database) throws -> Bool {
    try Int.fetchOne(
      db, sql: "SELECT 1 FROM rssEpisodeArchive WHERE episodeId = ? AND archivedAt IS NOT NULL", arguments: [row])
      != nil
  }

  @discardableResult
  public static func write(_ row: Int64, date: Date?, in db: Database) throws -> String {
    let revision = session + UUID().uuidString
    try db.execute(
      sql: """
        INSERT INTO rssEpisodeArchive(episodeId, archivedAt, revision) VALUES (?, ?, ?)
        ON CONFLICT(episodeId) DO UPDATE SET archivedAt = excluded.archivedAt, revision = excluded.revision
        """, arguments: [row, date, revision])
    if date != nil {
      try db.execute(
        sql: """
          UPDATE rssEpisodeNotificationLedger SET disposition = 'suppressedIneligible'
          WHERE disposition = 'pending' AND feedId = (SELECT feedId FROM rssEpisode WHERE id = ?)
            AND identityKey IN (SELECT identityKey FROM rssEpisode WHERE id = ?
                                UNION ALL SELECT alternateIdentityKey FROM rssEpisode WHERE id = ?)
          """, arguments: [row, row, row])
    }
    return revision
  }
}
