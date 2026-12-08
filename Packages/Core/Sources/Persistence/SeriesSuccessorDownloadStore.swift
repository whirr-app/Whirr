import Foundation
import GRDB

/// What the next-in-series download reads and writes: which book the listener is far enough into
/// to warrant a download of its successor, and the one-shot claims that stop a successor being
/// requested twice (see `SeriesSuccessorDownloadClaimMigration`).
public struct SeriesSuccessorDownloadStore: Sendable {
  /// A book qualifies as the base once the listener is this far in.
  static let baseThresholdFraction = 0.25

  private let database: AppDatabase

  public init(database: AppDatabase) {
    self.database = database
  }

  // MARK: - Base

  /// The server item id of the base book, or nil. Emits on a change of value only.
  ///
  /// It re-evaluates on every progress write, since `mediaProgress` is tracked, but the dedup keeps
  /// callers from running per tick.
  public func observeBase() -> AsyncStream<String?> {
    ObservationBridge.stream(
      in: database.dbWriter, deduplication: .unchangedValuesSuppressed
    ) { db in
      try Self.fetchBase(db)
    }
  }

  /// One-shot read of the same value `observeBase` emits.
  public func currentBase() async throws -> String? {
    try await database.readAsync { db in try Self.fetchBase(db) }
  }

  /// Pick, then test: the single most recently active unfinished audiobook is the base only if it
  /// is a quarter of the way through. An older book past a quarter does not stand in for a newer
  /// one below it.
  static func fetchBase(_ db: Database) throws -> String? {
    guard let accountId = try AccountRecord.fetchOne(db)?.id else { return nil }
    let recency = DefaultHomeReading.recency("progress")
    guard
      let row = try Row.fetchOne(
        db,
        sql: """
          SELECT
            item.serverItemId AS serverItemId,
            item.durationSeconds AS durationSeconds,
            progress.currentTime AS currentTime
          FROM mediaProgress AS progress
          JOIN item
            ON item.id = progress.itemId
            AND item.accountId = progress.accountId
          JOIN library
            ON library.id = item.libraryId
            AND library.accountId = item.accountId
          WHERE progress.accountId = ?
            AND progress.podcastEpisodeId IS NULL
            AND progress.isFinished = 0
            AND progress.currentTime > 0
            AND progress.hideFromContinueListening = 0
            AND item.mediaKind <> 'podcast'
            AND item.numAudioFiles > 0
            AND \(ItemVisibilityPredicate.sql)
          ORDER BY \(recency) IS NULL ASC, \(recency) DESC, item.serverItemId ASC
          LIMIT 1
          """,
        arguments: [accountId])
    else { return nil }
    let duration: Double = row["durationSeconds"] ?? 0
    let currentTime: Double = row["currentTime"]
    guard duration > 0, currentTime >= baseThresholdFraction * duration else { return nil }
    return row["serverItemId"]
  }

  // MARK: - Claims

  public func hasClaim(serverItemId: String) async throws -> Bool {
    try await database.readAsync { db in
      guard let accountId = try AccountRecord.fetchOne(db)?.id else { return false }
      return try Bool.fetchOne(
        db,
        sql: """
          SELECT EXISTS(
            SELECT 1 FROM seriesSuccessorDownloadClaim WHERE accountId = ? AND serverItemId = ?)
          """,
        arguments: [accountId, serverItemId]) ?? false
    }
  }

  /// Records that `serverItemId` was requested (or can never be) after `base`. Idempotent: the
  /// first claim stands.
  public func recordClaim(serverItemId: String, base: String, at date: Date) async throws {
    try await database.writeAsync { db in
      guard let accountId = try AccountRecord.fetchOne(db)?.id else { return }
      try db.execute(
        sql: """
          INSERT OR IGNORE INTO seriesSuccessorDownloadClaim
            (accountId, serverItemId, baseServerItemId, claimedAt)
          VALUES (?, ?, ?, ?)
          """,
        arguments: [accountId, serverItemId, base, date])
    }
  }
}
