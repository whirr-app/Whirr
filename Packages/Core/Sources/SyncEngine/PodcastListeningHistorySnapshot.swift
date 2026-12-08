import Foundation
import Persistence

/// The optional native listening section of the podcast backup file: seconds per device day per
/// show, keyed by feed fingerprint (SECURITY.md rule 23). Grouped by show, so a fingerprint, title
/// and author appear once per show.
public struct PodcastListeningHistorySnapshot: Codable, Sendable, Equatable {
  /// Sorted by `feed`.
  public let shows: [Show]

  public struct Show: Codable, Sendable, Equatable {
    public let feed: String
    /// From the show's latest credit.
    public let title: String?
    public let author: String?
    /// Sorted by `day`.
    public let days: [Day]

    public init(feed: String, title: String?, author: String?, days: [Day]) {
      self.feed = feed
      self.title = title
      self.author = author
      self.days = days
    }

    private enum CodingKeys: String, CodingKey { case feed, title, author, days }

    /// Throws for a show this build will not restore, so the section's lossy decode leaves it out.
    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      feed = try container.decode(String.self, forKey: .feed)
      title = try container.decodeIfPresent(String.self, forKey: .title)
      author = try container.decodeIfPresent(String.self, forKey: .author)
      days = try container.decode([Lossy<Day>].self, forKey: .days).compactMap(\.value)
      guard PodcastListeningHistorySnapshotCodec.isValid(self) else {
        throw DecodingError.dataCorruptedError(
          forKey: .feed, in: container, debugDescription: "Not a restorable show")
      }
    }
  }

  public struct Day: Codable, Sendable, Equatable {
    /// `YYYY-MM-DD` in the crediting device's calendar.
    public let day: String
    public let seconds: Double
    public let lastCreditedAt: Date

    public init(day: String, seconds: Double, lastCreditedAt: Date) {
      self.day = day
      self.seconds = seconds
      self.lastCreditedAt = lastCreditedAt
    }

    private enum CodingKeys: String, CodingKey { case day, seconds, lastCreditedAt }

    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      day = try container.decode(String.self, forKey: .day)
      seconds = try container.decode(Double.self, forKey: .seconds)
      lastCreditedAt = try container.decode(Date.self, forKey: .lastCreditedAt)
      guard PodcastListeningHistorySnapshotCodec.isValid(self) else {
        throw DecodingError.dataCorruptedError(
          forKey: .day, in: container, debugDescription: "Not a restorable day")
      }
    }
  }

  public init(shows: [Show]) {
    self.shows = shows
  }

  private enum CodingKeys: String, CodingKey { case shows }

  /// A show or day this build cannot read is left out, so the rest of the section and the podcast
  /// state beside it still restore.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    shows = try container.decode([Lossy<Show>].self, forKey: .shows).compactMap(\.value)
  }

  /// Show-days: two shows on one day are two.
  public var dayCount: Int { shows.reduce(0) { $0 + $1.days.count } }
  /// Calendar days with any listening.
  public var calendarDayCount: Int { Set(shows.flatMap { $0.days.map(\.day) }).count }

  private struct Lossy<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
  }
}

public enum PodcastListeningHistorySnapshotCodec {
  public typealias Show = PodcastListeningHistorySnapshot.Show
  public typealias Day = PodcastListeningHistorySnapshot.Day

  /// Over ten years of a heavy listener's show-days.
  public static let maxDays = 50_000
  /// Above 24 hours: a DST change, or a time-zone change mid-day, gives one device day more wall
  /// time, and the credit path clamps each credit, not each day.
  public static let maxSecondsPerDay = 100_000.0

  public struct Export: Sendable, Equatable {
    /// Nil when the ledger is empty.
    public let snapshot: PodcastListeningHistorySnapshot?
    /// Days left out past `maxDays`, or that the file could not carry.
    public let daysDropped: Int
  }

  // MARK: - Export

  public static func export(from database: AppDatabase) async throws -> Export {
    section(from: try await NativeListeningLedgerStore(database: database).backupDays())
  }

  /// The newest `maxDays` valid days, grouped by show.
  static func section(from rows: [NativeListeningBackupDay]) -> Export {
    let valid = rows.filter { row in
      PodcastFeedIdentity.validatedFingerprint(row.feedFingerprint) != nil
        && isValid(Day(day: row.dayKey, seconds: row.seconds, lastCreditedAt: row.lastCreditedAt))
    }
    let kept = valid.sorted { ($0.dayKey, $0.feedFingerprint) > ($1.dayKey, $1.feedFingerprint) }
      .prefix(maxDays)
    let dropped = rows.count - kept.count
    guard kept.isEmpty == false else { return Export(snapshot: nil, daysDropped: dropped) }
    let shows = Dictionary(grouping: kept, by: \.feedFingerprint)
      .sorted { $0.key < $1.key }
      .map { feed, rows in
        // The latest credit names the show, as the ledger's totals do.
        let latest = rows.max { $0.lastCreditedAt < $1.lastCreditedAt }
        return Show(
          feed: feed, title: latest?.showTitle.map(PodcastBackupSnapshotMapping.clipped),
          author: latest?.showAuthor.map(PodcastBackupSnapshotMapping.clipped),
          days: rows.sorted { $0.dayKey < $1.dayKey }.map {
            Day(day: $0.dayKey, seconds: $0.seconds, lastCreditedAt: $0.lastCreditedAt)
          })
      }
    return Export(snapshot: PodcastListeningHistorySnapshot(shows: shows), daysDropped: dropped)
  }

  // MARK: - Restore

  /// Show-days a restore would add or raise now.
  public static func preview(_ section: PodcastListeningHistorySnapshot?, in database: AppDatabase)
    async throws -> NativeListeningMergeOutcome
  {
    guard let section else { return NativeListeningMergeOutcome() }
    return try await NativeListeningLedgerStore(database: database).previewMerge(days(in: section))
  }

  /// Nil when the file has no section. Keeps the larger figure per show-day.
  public static func restore(_ section: PodcastListeningHistorySnapshot?, into database: AppDatabase)
    async throws -> NativeListeningMergeOutcome?
  {
    guard let section else { return nil }
    return try await NativeListeningLedgerStore(database: database).merge(days(in: section))
  }

  static func days(in section: PodcastListeningHistorySnapshot) -> [NativeListeningBackupDay] {
    section.shows.flatMap { show in
      show.days.map { day in
        NativeListeningBackupDay(
          dayKey: day.day, feedFingerprint: show.feed, seconds: day.seconds,
          lastCreditedAt: day.lastCreditedAt, showTitle: show.title, showAuthor: show.author)
      }
    }
  }

  // MARK: - Validation

  /// Only the cap: per-entry checks run in the lossy decoder, because a throw here fails the
  /// whole file.
  static func validate(_ section: PodcastListeningHistorySnapshot) throws {
    guard section.dayCount <= maxDays else { throw PodcastStateSnapshotCodecError.invalidValue }
  }

  static func isValid(_ show: Show) -> Bool {
    PodcastFeedIdentity.validatedFingerprint(show.feed) != nil
      && (show.title?.utf8.count ?? 0) <= PodcastBackupSnapshotMapping.maxTitleBytes
      && (show.author?.utf8.count ?? 0) <= PodcastBackupSnapshotMapping.maxTitleBytes
      && show.days.isEmpty == false
  }

  static func isValid(_ day: Day) -> Bool {
    isValidDayKey(day.day) && day.seconds.isFinite && day.seconds > 0
      && day.seconds <= maxSecondsPerDay && day.lastCreditedAt.timeIntervalSinceReferenceDate.isFinite
  }

  /// Exactly `NNNN-NN-NN`, naming a real Gregorian date.
  static func isValidDayKey(_ key: String) -> Bool {
    let bytes = Array(key.utf8)
    guard bytes.count == 10, bytes[4] == UInt8(ascii: "-"), bytes[7] == UInt8(ascii: "-") else {
      return false
    }
    for index in [0, 1, 2, 3, 5, 6, 8, 9] where (48...57).contains(bytes[index]) == false {
      return false
    }
    guard let year = Int(key.prefix(4)), let month = Int(key.dropFirst(5).prefix(2)),
      let day = Int(key.suffix(2)),
      let date = gregorian.date(from: DateComponents(year: year, month: month, day: day))
    else { return false }
    let parts = gregorian.dateComponents([.year, .month, .day], from: date)
    return parts.year == year && parts.month == month && parts.day == day
  }

  private static let gregorian: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
  }()
}
