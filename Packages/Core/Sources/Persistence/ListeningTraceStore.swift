import Foundation
import GRDB

/// How a run of continuous playback ended at its last sample.
public enum ListeningTraceClosing: String, Codable, Sendable, DatabaseValueConvertible {
  /// Playback jumped (a seek, a skip, a rate change) and carried straight on in a new run.
  case `break`
  /// Playback ended here: a pause, the book's end, a failure or a sleep timer.
  case stop
}

/// One point of the listening trace: the book position heard at a wall-clock moment.
public struct ListeningTraceSample: Sendable, Equatable {
  public let itemID: String
  public let recordedAt: Date
  /// Book seconds.
  public let position: Double
  /// Samples sharing a run are continuous playback and may be interpolated between.
  public let runId: Int64
  /// Set on a run's last sample when the recorder saw it end; `nil` otherwise.
  public let closing: ListeningTraceClosing?

  public init(
    itemID: String, recordedAt: Date, position: Double, runId: Int64,
    closing: ListeningTraceClosing? = nil
  ) {
    self.itemID = itemID
    self.recordedAt = recordedAt
    self.position = position
    self.runId = runId
    self.closing = closing
  }
}

/// The listening trace's persistence surface, for AppModel's recorder and offer model.
public protocol ListeningTraceStoring: Sendable {
  /// Writes the samples, dropping any whose item is not in the account's library.
  func append(_ samples: [ListeningTraceSample]) async throws
  /// The item's samples recorded within `from...to`, oldest first.
  func samples(itemID: String, from: Date, to: Date) async throws -> [ListeningTraceSample]
  /// The item's most recent sample.
  func latestSample(itemID: String) async throws -> ListeningTraceSample?
  func prune(olderThan cutoff: Date) async throws
  func clear() async throws
}

/// Composition default where no account database exists.
public struct NoOpListeningTraceStore: ListeningTraceStoring {
  public init() {}
  public func append(_ samples: [ListeningTraceSample]) async throws {}
  public func samples(itemID: String, from: Date, to: Date) async throws -> [ListeningTraceSample] {
    []
  }
  public func latestSample(itemID: String) async throws -> ListeningTraceSample? { nil }
  public func prune(olderThan cutoff: Date) async throws {}
  public func clear() async throws {}
}

/// Account-scoped access to `listeningTrace` (v109), sleep rewind's record of which book position
/// was playing at which clock time. Callers use ABS item ids; the store resolves them to `item`
/// rows, including soft-deleted ones, as playback does (`ItemPlaybackSettingsStore`).
public struct ListeningTraceStore: ListeningTraceStoring {
  private let database: AppDatabase
  public let accountId: Int64

  public init(database: AppDatabase, accountId: Int64) {
    self.database = database
    self.accountId = accountId
  }

  public func append(_ samples: [ListeningTraceSample]) async throws {
    guard samples.isEmpty == false else { return }
    let accountId = accountId
    try await database.writeAsync { db in
      var rowIDs: [String: Int64?] = [:]
      for sample in samples {
        let rowID: Int64?
        if let known = rowIDs[sample.itemID] {
          rowID = known
        } else {
          rowID = try Self.itemRowID(db, accountId: accountId, itemID: sample.itemID)
          rowIDs[sample.itemID] = rowID
        }
        guard let rowID else { continue }
        var record = ListeningTraceRecord(
          accountId: accountId, itemId: rowID, recordedAt: sample.recordedAt,
          position: sample.position, runId: sample.runId, closing: sample.closing)
        try record.insert(db)
      }
    }
  }

  public func samples(itemID: String, from: Date, to: Date) async throws -> [ListeningTraceSample] {
    let accountId = accountId
    return try await database.readAsync { db in
      let rows = try Row.fetchAll(
        db,
        sql: """
          SELECT trace.recordedAt, trace.position, trace.runId, trace.closing
          FROM listeningTrace AS trace
          JOIN item ON item.id = trace.itemId
          WHERE trace.accountId = ? AND item.serverItemId = ?
            AND trace.recordedAt >= ? AND trace.recordedAt <= ?
          ORDER BY trace.recordedAt, trace.id
          """,
        arguments: [accountId, itemID, from, to])
      return rows.map { Self.sample(itemID: itemID, row: $0) }
    }
  }

  public func latestSample(itemID: String) async throws -> ListeningTraceSample? {
    let accountId = accountId
    return try await database.readAsync { db in
      try Row.fetchOne(
        db,
        sql: """
          SELECT trace.recordedAt, trace.position, trace.runId, trace.closing
          FROM listeningTrace AS trace
          JOIN item ON item.id = trace.itemId
          WHERE trace.accountId = ? AND item.serverItemId = ?
          ORDER BY trace.recordedAt DESC, trace.id DESC
          LIMIT 1
          """,
        arguments: [accountId, itemID]
      ).map { Self.sample(itemID: itemID, row: $0) }
    }
  }

  public func prune(olderThan cutoff: Date) async throws {
    let accountId = accountId
    try await database.writeAsync { db in
      try db.execute(
        sql: "DELETE FROM listeningTrace WHERE accountId = ? AND recordedAt < ?",
        arguments: [accountId, cutoff])
    }
  }

  public func clear() async throws {
    let accountId = accountId
    try await database.writeAsync { db in
      try db.execute(sql: "DELETE FROM listeningTrace WHERE accountId = ?", arguments: [accountId])
    }
  }

  private static func sample(itemID: String, row: Row) -> ListeningTraceSample {
    ListeningTraceSample(
      itemID: itemID, recordedAt: row["recordedAt"], position: row["position"],
      runId: row["runId"], closing: row["closing"])
  }

  private static func itemRowID(_ db: Database, accountId: Int64, itemID: String) throws -> Int64? {
    try Int64.fetchOne(
      db, sql: "SELECT id FROM item WHERE accountId = ? AND serverItemId = ? LIMIT 1",
      arguments: [accountId, itemID])
  }
}
