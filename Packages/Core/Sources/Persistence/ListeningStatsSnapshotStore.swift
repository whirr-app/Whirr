import Foundation
import GRDB

/// The last listening-stats figures fetched for an account. `SyncEngine` derives it from
/// `GET /api/me/listening-stats` and trims it before storing.
public struct ListeningStatsSnapshot: Sendable, Equatable {
  /// One server calendar day: `date` is the server's `YYYY-MM-DD` key.
  public struct Day: Sendable, Equatable, Codable {
    public let date: String
    public let seconds: Double

    public init(date: String, seconds: Double) {
      self.date = date
      self.seconds = seconds
    }
  }

  public struct Title: Sendable, Equatable {
    /// Where the listening was counted: an Audiobookshelf item, or a podcast followed in Whirr
    /// and recorded on this device.
    public enum Source: Sendable, Equatable, Hashable {
      case server(itemId: String)
      case native(feedFingerprint: String)
    }

    public let source: Source
    public let title: String?
    public let author: String?
    public let seconds: Double

    public init(source: Source, title: String?, author: String?, seconds: Double) {
      self.source = source
      self.title = title
      self.author = author
      self.seconds = seconds
    }

    public init(serverItemId: String, title: String?, author: String?, seconds: Double) {
      self.init(source: .server(itemId: serverItemId), title: title, author: author, seconds: seconds)
    }

    /// The Audiobookshelf item id, or nil for native listening.
    public var serverItemId: String? {
      guard case .server(let itemId) = source else { return nil }
      return itemId
    }

    /// Row identity, unique across sources. Never an item id: a native title's id must not reach
    /// `PodcastSourceIdentity(itemId:)` or an Audiobookshelf request.
    public var id: String {
      switch source {
      case .server(let itemId): itemId
      case .native(let feedFingerprint): "native:" + feedFingerprint
      }
    }
  }

  public let fetchedAt: Date
  public let totalSeconds: Double
  /// Oldest first.
  public let days: [Day]
  /// Keyed by `Calendar` weekday number, Sunday = 1.
  public let weekdaySeconds: [Int: Double]
  /// Largest first.
  public let titles: [Title]
  /// Whether this device's native listening ledger contributed, which `titles` alone cannot say
  /// once its shows fall outside the retained titles. Never stored: a stored snapshot is the
  /// server's alone.
  public let includesNativeListening: Bool

  public init(
    fetchedAt: Date, totalSeconds: Double, days: [Day], weekdaySeconds: [Int: Double], titles: [Title],
    includesNativeListening: Bool = false
  ) {
    self.fetchedAt = fetchedAt
    self.totalSeconds = totalSeconds
    self.days = days
    self.weekdaySeconds = weekdaySeconds
    self.titles = titles
    self.includesNativeListening = includesNativeListening
  }
}

/// One row per account in `listeningStatsSnapshot` (v88), replaced whole on each successful fetch.
public struct ListeningStatsSnapshotStore: Sendable {
  private let database: AppDatabase

  public init(database: AppDatabase) {
    self.database = database
  }

  /// The stored snapshot, or `nil` when there is none or its payload no longer decodes. A cache
  /// that cannot be read is treated as absent: the next fetch replaces it.
  public func snapshot(accountId: Int64) async throws -> ListeningStatsSnapshot? {
    try await database.readAsync { db in
      guard
        let row = try Row.fetchOne(
          db,
          sql: """
            SELECT fetchedAt, totalSeconds, daysJSON, weekdaysJSON, titlesJSON
            FROM listeningStatsSnapshot WHERE accountId = ?
            """,
          arguments: [accountId])
      else { return nil }
      let decoder = JSONDecoder()
      let daysJSON: String = row["daysJSON"]
      let weekdaysJSON: String = row["weekdaysJSON"]
      let titlesJSON: String = row["titlesJSON"]
      guard
        let days = try? decoder.decode([ListeningStatsSnapshot.Day].self, from: Data(daysJSON.utf8)),
        let weekdays = try? decoder.decode([String: Double].self, from: Data(weekdaysJSON.utf8)),
        let titles = try? decoder.decode([StoredTitle].self, from: Data(titlesJSON.utf8))
      else { return nil }
      var weekdaySeconds: [Int: Double] = [:]
      for (key, seconds) in weekdays {
        guard let weekday = Int(key), (1...7).contains(weekday) else { return nil }
        weekdaySeconds[weekday] = seconds
      }
      return ListeningStatsSnapshot(
        fetchedAt: row["fetchedAt"], totalSeconds: row["totalSeconds"], days: days,
        weekdaySeconds: weekdaySeconds, titles: titles.map(\.snapshotTitle))
    }
  }

  public func replace(accountId: Int64, with snapshot: ListeningStatsSnapshot) async throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let daysJSON = String(decoding: try encoder.encode(snapshot.days), as: UTF8.self)
    let weekdaysJSON = String(
      decoding: try encoder.encode(
        Dictionary(uniqueKeysWithValues: snapshot.weekdaySeconds.map { (String($0.key), $0.value) })),
      as: UTF8.self)
    // Only server titles are stored: the merged value with native titles is never written.
    let titlesJSON = String(
      decoding: try encoder.encode(snapshot.titles.compactMap(StoredTitle.init)), as: UTF8.self)
    try await database.writeAsync { db in
      try db.execute(
        sql: """
          INSERT INTO listeningStatsSnapshot
            (accountId, fetchedAt, totalSeconds, daysJSON, weekdaysJSON, titlesJSON)
          VALUES (?, ?, ?, ?, ?, ?)
          ON CONFLICT(accountId) DO UPDATE SET
            fetchedAt = excluded.fetchedAt,
            totalSeconds = excluded.totalSeconds,
            daysJSON = excluded.daysJSON,
            weekdaysJSON = excluded.weekdaysJSON,
            titlesJSON = excluded.titlesJSON
          """,
        arguments: [accountId, snapshot.fetchedAt, snapshot.totalSeconds, daysJSON, weekdaysJSON, titlesJSON])
    }
  }
}

/// v88's stored title form. Its property names and synthesized coding, under `.sortedKeys`, keep
/// the stored JSON byte for byte what builds before `Title.Source` wrote.
private struct StoredTitle: Codable {
  let serverItemId: String
  let title: String?
  let author: String?
  let seconds: Double

  init?(_ title: ListeningStatsSnapshot.Title) {
    guard let itemId = title.serverItemId else { return nil }
    serverItemId = itemId
    self.title = title.title
    author = title.author
    seconds = title.seconds
  }

  var snapshotTitle: ListeningStatsSnapshot.Title {
    ListeningStatsSnapshot.Title(
      serverItemId: serverItemId, title: title, author: author, seconds: seconds)
  }
}
