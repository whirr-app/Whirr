import Foundation
import GRDB

/// What the native listening ledger holds, read as aggregates.
public struct NativeListeningTotals: Sendable, Equatable {
  public struct Day: Sendable, Equatable {
    /// `YYYY-MM-DD` in the device calendar at credit time, the form server day keys take.
    public let dayKey: String
    public let seconds: Double

    public init(dayKey: String, seconds: Double) {
      self.dayKey = dayKey
      self.seconds = seconds
    }
  }

  public struct Show: Sendable, Equatable {
    public let feedFingerprint: String
    /// The show's title and author at its latest credit.
    public let title: String?
    public let author: String?
    /// All-time seconds.
    public let seconds: Double

    public init(feedFingerprint: String, title: String?, author: String?, seconds: Double) {
      self.feedFingerprint = feedFingerprint
      self.title = title
      self.author = author
      self.seconds = seconds
    }
  }

  /// The most recent `NativeListeningLedgerStore.retainedDays` days with listening, oldest first.
  public let days: [Day]
  /// Every show ever credited, largest first.
  public let shows: [Show]
  /// All-time seconds by `Calendar` weekday (Sunday = 1), folded over every day in the ledger.
  public let weekdaySeconds: [Int: Double]
  public let totalSeconds: Double
  public let lastCreditedAt: Date?

  public init(
    days: [Day], shows: [Show], weekdaySeconds: [Int: Double], totalSeconds: Double,
    lastCreditedAt: Date?
  ) {
    self.days = days
    self.shows = shows
    self.weekdaySeconds = weekdaySeconds
    self.totalSeconds = totalSeconds
    self.lastCreditedAt = lastCreditedAt
  }

  public static let empty = NativeListeningTotals(
    days: [], shows: [], weekdaySeconds: [:], totalSeconds: 0, lastCreditedAt: nil)

  public var isEmpty: Bool { shows.isEmpty }
}

/// The native listening ledger's surface, for the RSS playback coordinator (credit) and the
/// merged stats provider (totals, changes, clear).
public protocol NativeListeningLedgerStoring: Sendable {
  /// Adds `seconds` heard of an `rssEpisode` row to its show's entry for the calendar day of
  /// `date`. Returns whether anything was written.
  @discardableResult
  func credit(episodeRowID: Int64, seconds: Double, at date: Date, calendar: Calendar)
    async throws -> Bool
  func totals(calendar: Calendar) async throws -> NativeListeningTotals
  /// Yields once for the current state, then after every credit or clear.
  func changes() -> AsyncStream<Void>
  func clear() async throws
}

/// Composition default where no database exists.
public struct NoOpNativeListeningLedgerStore: NativeListeningLedgerStoring {
  public init() {}
  public func credit(episodeRowID: Int64, seconds: Double, at date: Date, calendar: Calendar)
    async throws -> Bool
  { false }
  public func totals(calendar: Calendar) async throws -> NativeListeningTotals { .empty }
  public func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
  public func clear() async throws {}
}

/// The single writer of `nativeListeningDay` (v110): seconds heard per device calendar day per
/// followed show, keyed by feed fingerprint. Device-owned and never synced (SECURITY.md rule 23).
public struct NativeListeningLedgerStore: NativeListeningLedgerStoring {
  /// How many days `totals` returns, matching what the server's stats can show.
  public static let retainedDays = 400

  let database: AppDatabase

  public init(database: AppDatabase) {
    self.database = database
  }

  @discardableResult
  public func credit(episodeRowID: Int64, seconds: Double, at date: Date, calendar: Calendar)
    async throws -> Bool
  {
    guard Self.isCreditable(seconds) else { return false }
    return try await database.writeAsync { db in
      try Self.credit(
        in: db, episodeRowID: episodeRowID, seconds: seconds, at: date, calendar: calendar)
    }
  }

  /// The same credit inside a caller's transaction, so a write that applies a listen can count it
  /// atomically.
  @discardableResult
  public static func credit(
    in db: Database, episodeRowID: Int64, seconds: Double, at date: Date, calendar: Calendar
  ) throws -> Bool {
    guard isCreditable(seconds) else { return false }
    guard
      let show = try Row.fetchOne(
        db,
        sql: """
          SELECT feed.podcastFeedFingerprint, feed.title, feed.author
          FROM rssEpisode AS episode
          JOIN rssFeed AS feed ON feed.id = episode.feedId
          WHERE episode.id = ?
          """,
        arguments: [episodeRowID]),
      let fingerprint = PodcastFeedIdentity.validatedFingerprint(show["podcastFeedFingerprint"])
    else { return false }
    let title: String? = show["title"]
    let author: String? = show["author"]
    try db.execute(
      sql: """
        INSERT INTO nativeListeningDay
          (dayKey, feedFingerprint, seconds, lastCreditedAt, showTitle, showAuthor)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT (dayKey, feedFingerprint) DO UPDATE SET
          seconds = seconds + excluded.seconds,
          lastCreditedAt = excluded.lastCreditedAt,
          showTitle = excluded.showTitle,
          showAuthor = excluded.showAuthor
        """,
      arguments: [dayKey(for: date, calendar: calendar), fingerprint, seconds, date, title, author])
    return true
  }

  public func totals(calendar: Calendar) async throws -> NativeListeningTotals {
    try await database.readAsync { db in
      // One row per listening day (a few thousand over a decade), so every day can be folded into
      // the all-time weekday totals.
      let dayRows = try Row.fetchAll(
        db,
        sql: """
          SELECT dayKey, TOTAL(seconds) AS total FROM nativeListeningDay
          GROUP BY dayKey ORDER BY dayKey
          """)
      var weekdaySeconds: [Int: Double] = [:]
      let days = dayRows.map { row in
        NativeListeningTotals.Day(dayKey: row["dayKey"], seconds: row["total"])
      }
      for day in days {
        guard let date = Self.date(forKey: day.dayKey, calendar: calendar) else { continue }
        weekdaySeconds[calendar.component(.weekday, from: date), default: 0] += day.seconds
      }
      // With exactly one MAX() aggregate, SQLite takes the bare title and author columns from the
      // row holding the maximum: the show's latest credit.
      let showRows = try Row.fetchAll(
        db,
        sql: """
          SELECT feedFingerprint, TOTAL(seconds) AS total, MAX(lastCreditedAt) AS latest,
            showTitle, showAuthor
          FROM nativeListeningDay
          GROUP BY feedFingerprint
          ORDER BY total DESC, feedFingerprint
          """)
      let shows = showRows.map { row in
        NativeListeningTotals.Show(
          feedFingerprint: row["feedFingerprint"], title: row["showTitle"],
          author: row["showAuthor"], seconds: row["total"])
      }
      let latest = showRows.compactMap { row -> Date? in row["latest"] }.max()
      return NativeListeningTotals(
        days: Array(days.suffix(Self.retainedDays)), shows: shows,
        weekdaySeconds: weekdaySeconds, totalSeconds: shows.reduce(0) { $0 + $1.seconds },
        lastCreditedAt: latest)
    }
  }

  public func changes() -> AsyncStream<Void> {
    let signatures = ObservationBridge.stream(
      in: database.dbWriter, deduplication: .unchangedValuesSuppressed
    ) { db in
      try Signature(db)
    }
    return AsyncStream { continuation in
      let task = Task {
        for await _ in signatures { continuation.yield(()) }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  public func clear() async throws {
    try await database.writeAsync { db in
      try db.execute(sql: "DELETE FROM nativeListeningDay")
    }
  }

  /// A credit always adds positive seconds and a clear removes rows, so either moves this.
  private struct Signature: Equatable, Sendable {
    let rows: Int
    let seconds: Double

    init(_ db: Database) throws {
      let row = try Row.fetchOne(
        db, sql: "SELECT COUNT(*) AS rows, TOTAL(seconds) AS seconds FROM nativeListeningDay")
      rows = row?["rows"] ?? 0
      seconds = row?["seconds"] ?? 0
    }
  }

  static func isCreditable(_ seconds: Double) -> Bool {
    seconds.isFinite && seconds > 0
  }

  /// The same `YYYY-MM-DD` form `ListeningStatsSummary` keys days by.
  static func dayKey(for date: Date, calendar: Calendar) -> String {
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
  }

  private static func date(forKey key: String, calendar: Calendar) -> Date? {
    let parts = key.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.count == 3,
      let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2])
    else { return nil }
    return calendar.date(from: DateComponents(year: year, month: month, day: day))
  }
}
