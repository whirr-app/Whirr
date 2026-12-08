import Foundation
import GRDB

/// One ledger row as the podcast backup file carries it.
public struct NativeListeningBackupDay: Sendable, Equatable {
  /// `YYYY-MM-DD` in the crediting device's calendar.
  public let dayKey: String
  public let feedFingerprint: String
  public let seconds: Double
  public let lastCreditedAt: Date
  public let showTitle: String?
  public let showAuthor: String?

  public init(
    dayKey: String, feedFingerprint: String, seconds: Double, lastCreditedAt: Date,
    showTitle: String?, showAuthor: String?
  ) {
    self.dayKey = dayKey
    self.feedFingerprint = feedFingerprint
    self.seconds = seconds
    self.lastCreditedAt = lastCreditedAt
    self.showTitle = showTitle
    self.showAuthor = showAuthor
  }
}

/// What merging backup days did, or would do, to the ledger.
public struct NativeListeningMergeOutcome: Sendable, Equatable {
  /// Show-days the ledger did not have.
  public var daysAdded = 0
  /// Show-days whose seconds the file raised.
  public var daysRaised = 0
  /// Calendar days among those added or raised, for copy: two shows on one day are one day.
  public var calendarDays = 0

  public init(daysAdded: Int = 0, daysRaised: Int = 0, calendarDays: Int = 0) {
    self.daysAdded = daysAdded
    self.daysRaised = daysRaised
    self.calendarDays = calendarDays
  }

  public var changedDays: Int { daysAdded + daysRaised }
}

extension NativeListeningLedgerStore {
  /// What one incoming day does to the row it meets.
  enum MergeAction: Equatable {
    case add, raise
    /// The seconds stay, but a later credit in the file brings its title, author and time.
    case retitle
    case unchanged
  }

  /// Every row, ordered by day then show.
  public func backupDays() async throws -> [NativeListeningBackupDay] {
    try await database.readAsync { db in try Self.allDays(in: db) }
  }

  /// The counts `merge` would report now, without writing.
  public func previewMerge(_ days: [NativeListeningBackupDay]) async throws -> NativeListeningMergeOutcome {
    try await database.readAsync { db in try Self.plan(days, in: db).outcome }
  }

  /// Folds backup days into the ledger, keeping the larger figure per show-day, in one
  /// transaction.
  @discardableResult
  public func merge(_ days: [NativeListeningBackupDay]) async throws -> NativeListeningMergeOutcome {
    try await database.writeAsync { db in
      let plan = try Self.plan(days, in: db)
      let statement = try db.makeStatement(
        sql: """
          INSERT INTO nativeListeningDay
            (dayKey, feedFingerprint, seconds, lastCreditedAt, showTitle, showAuthor)
          VALUES (?, ?, ?, ?, ?, ?)
          ON CONFLICT (dayKey, feedFingerprint) DO UPDATE SET
            seconds = excluded.seconds,
            lastCreditedAt = excluded.lastCreditedAt,
            showTitle = excluded.showTitle,
            showAuthor = excluded.showAuthor
          """)
      for row in plan.writes {
        try statement.execute(arguments: [
          row.dayKey, row.feedFingerprint, row.seconds, row.lastCreditedAt, row.showTitle,
          row.showAuthor,
        ])
      }
      return plan.outcome
    }
  }

  /// The row that results from `incoming` meeting `existing`, and how to count it. Seconds and
  /// credit time take the larger. Title and author follow a strictly later credit, and a missing
  /// one never blanks what the device has.
  static func merged(
    _ incoming: NativeListeningBackupDay, over existing: NativeListeningBackupDay?
  ) -> (row: NativeListeningBackupDay, action: MergeAction) {
    guard let existing else { return (incoming, .add) }
    let later = incoming.lastCreditedAt > existing.lastCreditedAt
    let raised = incoming.seconds > existing.seconds
    guard raised || later else { return (existing, .unchanged) }
    let row = NativeListeningBackupDay(
      dayKey: existing.dayKey, feedFingerprint: existing.feedFingerprint,
      seconds: max(existing.seconds, incoming.seconds),
      lastCreditedAt: max(existing.lastCreditedAt, incoming.lastCreditedAt),
      showTitle: later ? incoming.showTitle ?? existing.showTitle : existing.showTitle,
      showAuthor: later ? incoming.showAuthor ?? existing.showAuthor : existing.showAuthor)
    return (row, raised ? .raise : .retitle)
  }

  private static func plan(_ days: [NativeListeningBackupDay], in db: Database) throws
    -> (writes: [NativeListeningBackupDay], outcome: NativeListeningMergeOutcome)
  {
    var current: [String: NativeListeningBackupDay] = [:]
    for row in try allDays(in: db) { current[key(row)] = row }
    var written: [String: NativeListeningBackupDay] = [:]
    var added = Set<String>()
    var raised = Set<String>()
    var calendarDays = Set<String>()
    // The table's CHECK would fail the whole merge on one bad figure; the codec should have
    // dropped it already.
    for day in days where isCreditable(day.seconds) {
      let key = key(day)
      let (row, action) = merged(day, over: current[key])
      switch action {
      case .unchanged: continue
      case .add:
        added.insert(key)
        calendarDays.insert(day.dayKey)
      case .raise:
        if added.contains(key) == false { raised.insert(key) }
        calendarDays.insert(day.dayKey)
      case .retitle: break
      }
      current[key] = row
      written[key] = row
    }
    return (
      written.keys.sorted().compactMap { written[$0] },
      NativeListeningMergeOutcome(
        daysAdded: added.count, daysRaised: raised.count, calendarDays: calendarDays.count)
    )
  }

  private static func allDays(in db: Database) throws -> [NativeListeningBackupDay] {
    try Row.fetchAll(
      db,
      sql: """
        SELECT dayKey, feedFingerprint, seconds, lastCreditedAt, showTitle, showAuthor
        FROM nativeListeningDay ORDER BY dayKey, feedFingerprint
        """
    ).map { row in
      NativeListeningBackupDay(
        dayKey: row["dayKey"], feedFingerprint: row["feedFingerprint"], seconds: row["seconds"],
        lastCreditedAt: row["lastCreditedAt"], showTitle: row["showTitle"],
        showAuthor: row["showAuthor"])
    }
  }

  private static func key(_ day: NativeListeningBackupDay) -> String {
    "\(day.dayKey)|\(day.feedFingerprint)"
  }
}
