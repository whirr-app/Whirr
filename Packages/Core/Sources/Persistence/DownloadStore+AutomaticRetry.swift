import Foundation
import GRDB

/// The persisted half of the bounded retry of failed downloads, manual and automatic alike. The
/// store holds the count and deadline; the policy that computes them lives in SyncEngine.
extension DownloadStore {
  /// Gives a failed row a retry deadline, whatever its origin. Guarded in SQL so a row the user has
  /// already retried or deleted is left alone. Returns whether the row was armed.
  @discardableResult
  public func armAutomaticRetryAsync(downloadId: Int64, notBefore: Date) async throws -> Bool {
    try await database.writeAsync { db in
      try db.execute(
        sql: """
          UPDATE download SET autoRetryNotBefore = ?
          WHERE id = ? AND state = ?
          """,
        arguments: [notBefore, downloadId, DownloadState.failed.rawValue])
      return db.changesCount > 0
    }
  }

  /// Failed rows of the given origins whose deadline has passed, earliest deadline first. The
  /// origin filter runs before the `LIMIT`, so rows of an origin the caller is holding cannot fill
  /// the limit and starve the rest. An empty set returns nothing without querying.
  public func fetchDueAutomaticRetriesAsync(
    now: Date, limit: Int, eligibleOrigins: Set<DownloadOrigin>
  ) async throws -> [DownloadRecord] {
    guard eligibleOrigins.isEmpty == false else { return [] }
    let origins = Array(eligibleOrigins)
    let placeholders = databaseQuestionMarks(count: origins.count)
    return try await database.readAsync { db in
      try DownloadRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM download
          WHERE state = ? AND origin IN (\(placeholders)) AND autoRetryNotBefore IS NOT NULL
            AND autoRetryNotBefore <= ?
          ORDER BY autoRetryNotBefore, id
          LIMIT ?
          """,
        arguments: StatementArguments(
          [DownloadState.failed.rawValue] + origins.map(\.rawValue) + [now, limit] as [any DatabaseValueConvertible]))
    }
  }

  /// Moves one due row `.failed -> .pending` and spends one attempt, in one guarded write. Returns
  /// `nil` when the row is no longer due, so a repeated sweep cannot spend a second attempt.
  public func requeueAutomaticRetryAsync(downloadId: Int64, now: Date) async throws -> DownloadRecord? {
    try await database.writeAsync { db in
      try db.execute(
        sql: """
          UPDATE download
          SET state = ?, holdReason = NULL, errorCategory = NULL, autoRetryNotBefore = NULL,
              autoRetryCount = autoRetryCount + 1
          WHERE id = ? AND state = ? AND autoRetryNotBefore IS NOT NULL
            AND autoRetryNotBefore <= ?
          """,
        arguments: [
          DownloadState.pending.rawValue, downloadId, DownloadState.failed.rawValue, now,
        ])
      guard db.changesCount > 0 else { return nil }
      return try DownloadRecord.fetchOne(db, key: downloadId)
    }
  }
}
