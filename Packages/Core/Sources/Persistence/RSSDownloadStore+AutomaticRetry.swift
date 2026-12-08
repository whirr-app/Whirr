import Foundation
import GRDB

/// The RSS twin of `DownloadStore+AutomaticRetry.swift`, under the same rules: any failed row of
/// either origin can be armed, listed as due and requeued.
extension RSSDownloadStore {
  @discardableResult
  public func armAutomaticRetryAsync(downloadId: Int64, notBefore: Date) async throws -> Bool {
    try await database.writeAsync { db in
      try db.execute(
        sql: """
          UPDATE rssDownload SET autoRetryNotBefore = ?
          WHERE id = ? AND state = ?
          """,
        arguments: [notBefore, downloadId, DownloadState.failed.rawValue])
      return db.changesCount > 0
    }
  }

  public func fetchDueAutomaticRetriesAsync(
    now: Date, limit: Int, eligibleOrigins: Set<DownloadOrigin>
  ) async throws -> [RSSDownloadRecord] {
    guard eligibleOrigins.isEmpty == false else { return [] }
    let origins = Array(eligibleOrigins)
    let placeholders = databaseQuestionMarks(count: origins.count)
    return try await database.readAsync { db in
      try RSSDownloadRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM rssDownload
          WHERE state = ? AND origin IN (\(placeholders)) AND autoRetryNotBefore IS NOT NULL
            AND autoRetryNotBefore <= ?
          ORDER BY autoRetryNotBefore, id
          LIMIT ?
          """,
        arguments: StatementArguments(
          [DownloadState.failed.rawValue] + origins.map(\.rawValue) + [now, limit] as [any DatabaseValueConvertible]))
    }
  }

  public func requeueAutomaticRetryAsync(downloadId: Int64, now: Date) async throws -> RSSDownloadRecord? {
    try await database.writeAsync { db in
      try db.execute(
        sql: """
          UPDATE rssDownload
          SET state = ?, holdReason = NULL, errorCode = NULL, autoRetryNotBefore = NULL,
              autoRetryCount = autoRetryCount + 1, updatedAt = ?
          WHERE id = ? AND state = ? AND autoRetryNotBefore IS NOT NULL
            AND autoRetryNotBefore <= ?
          """,
        arguments: [
          DownloadState.pending.rawValue, now, downloadId, DownloadState.failed.rawValue, now,
        ])
      guard db.changesCount > 0 else { return nil }
      return try RSSDownloadRecord.fetchOne(db, key: downloadId)
    }
  }
}
