import Foundation
import GRDB

/// The book that follows another in its series, for the Up Next suggestion and the series
/// download.
public struct SeriesSuccessor: Sendable, Equatable {
  public let serverItemId: String
  public let title: String
  /// The successor's own entry for the series being followed, as the server writes it
  /// ("Discworld #6").
  public let seriesLabel: String
  public let isAudioDownloaded: Bool

  public init(serverItemId: String, title: String, seriesLabel: String, isAudioDownloaded: Bool) {
    self.serverItemId = serverItemId
    self.title = title
    self.seriesLabel = seriesLabel
    self.isAudioDownloaded = isAudioDownloaded
  }
}

public protocol SeriesSuccessorReading: Sendable {
  /// The next audiobook after `baseItemID` in its series, or nil when there is no unambiguous one.
  /// Reads local rows only. Throws only when the read itself failed.
  func successor(afterItem baseItemID: String) async throws -> SeriesSuccessor?
}

public struct NoOpSeriesSuccessorReading: SeriesSuccessorReading {
  public init() {}
  public func successor(afterItem baseItemID: String) async throws -> SeriesSuccessor? { nil }
}

/// The successor rule. Deliberately narrower than Continue Series, which offers the first unread
/// book of a series:
/// - only strictly later books (by the server's numeric sequence) in the base book's own library;
/// - finished books are passed over, but the first unfinished later book must have audio files,
///   or there is no successor: never skip past an unread book;
/// - "has audio" is a positive `numAudioFiles`, not `ItemMediaCategory`, which calls an item with
///   no signals yet an audiobook;
/// - a book in several series gets a successor only when every series names the same one;
/// - a series hidden from Continue Series has none (as far as the local entity index can tell);
/// - the library's later-books-only setting is not read, since strictly later already implies it.
public struct DefaultSeriesSuccessorReading: SeriesSuccessorReading {
  let database: AppDatabase

  public init(database: AppDatabase) {
    self.database = database
  }

  public func successor(afterItem baseItemID: String) async throws -> SeriesSuccessor? {
    try await database.readAsync { db in
      guard let accountId = try AccountRecord.fetchOne(db)?.id,
        let base = try Self.fetchBase(db, accountId: accountId, serverItemId: baseItemID),
        base.hasAudio, base.entries.isEmpty == false
      else { return nil }

      let hidden = try DefaultHomeReading.hiddenSeriesNames(db, accountId: accountId)
      guard base.entries.allSatisfy({ hidden.contains($0.normalizedName) == false }) else {
        return nil
      }

      let candidates = try Self.fetchCandidates(db, base: base)
      var chosen: Candidate?
      for entry in base.entries {
        guard let next = Self.successor(of: entry, in: candidates) else { return nil }
        if let chosen, chosen.serverItemId != next.serverItemId { return nil }
        chosen = next
      }
      guard let chosen,
        let label = chosen.entries.first(where: {
          $0.normalizedName == base.entries[0].normalizedName
        })
      else { return nil }
      return SeriesSuccessor(
        serverItemId: chosen.serverItemId, title: chosen.title, seriesLabel: label.display,
        isAudioDownloaded: chosen.isAudioDownloaded)
    }
  }

  // MARK: - Rule

  /// The first unfinished book after `entry` in its series, provided it has audio.
  private static func successor(of entry: Entry, in candidates: [Candidate]) -> Candidate? {
    guard let baseValue = entry.sequenceValue else { return nil }
    let later =
      candidates
      .compactMap { candidate -> (key: SeriesOrderKey, candidate: Candidate)? in
        guard
          let match = candidate.entries.first(where: { $0.normalizedName == entry.normalizedName }),
          let value = match.sequenceValue, value > baseValue
        else { return nil }
        return (
          SeriesOrderKey(
            sequenceValue: value, sequence: match.sequence, sortTitle: candidate.sortTitle,
            serverItemId: candidate.serverItemId),
          candidate
        )
      }
      .sorted { SeriesOrderKey.precedes($0.key, $1.key) }
    guard let next = later.first(where: { $0.candidate.isFinished == false })?.candidate else {
      return nil
    }
    return next.hasAudio ? next : nil
  }

  // MARK: - Rows

  struct Entry {
    let normalizedName: String
    let sequence: String?
    let sequenceValue: Double?
    let display: String

    static func entries(from seriesName: String?) -> [Entry] {
      SeriesFlattenedName.entries(from: seriesName).map { entry in
        Entry(
          normalizedName: AuthorSeriesEntity.normalizedName(entry.name), sequence: entry.sequence,
          sequenceValue: SeriesFlattenedName.sequenceValue(entry.sequence),
          display: entry.sequence.map { "\(entry.name) #\($0)" } ?? entry.name)
      }
    }
  }

  struct Base {
    let itemRowId: Int64
    let libraryId: Int64
    let hasAudio: Bool
    let entries: [Entry]
  }

  struct Candidate {
    let serverItemId: String
    let title: String
    let sortTitle: String
    let hasAudio: Bool
    let isFinished: Bool
    let isAudioDownloaded: Bool
    let entries: [Entry]
  }

  private static func fetchBase(
    _ db: Database, accountId: Int64, serverItemId: String
  ) throws -> Base? {
    guard
      let row = try Row.fetchOne(
        db,
        sql: """
          SELECT item.id AS itemRowId, item.libraryId AS libraryId,
                 item.numAudioFiles AS numAudioFiles, item.seriesName AS seriesName
          FROM item
          JOIN library
            ON library.id = item.libraryId
            AND library.accountId = item.accountId
          WHERE item.accountId = ?
            AND item.serverItemId = ?
            AND item.mediaKind <> 'podcast'
            AND \(ItemVisibilityPredicate.sql)
          """,
        arguments: [accountId, serverItemId])
    else { return nil }
    return Base(
      itemRowId: row["itemRowId"], libraryId: row["libraryId"],
      hasAudio: ((row["numAudioFiles"] as Int?) ?? 0) > 0,
      entries: Entry.entries(from: row["seriesName"]))
  }

  private static func fetchCandidates(_ db: Database, base: Base) throws -> [Candidate] {
    try Row.fetchAll(
      db,
      sql: """
        WITH \(DefaultHomeReading.downloadRollupCTE)
        SELECT item.serverItemId AS serverItemId, item.title AS title,
               item.sortTitle AS sortTitle, item.numAudioFiles AS numAudioFiles,
               item.seriesName AS seriesName,
               COALESCE(mediaProgress.isFinished, 0) AS isFinished,
               COALESCE(downloadItemRollup.audioDownloaded, 0) AS audioDownloaded
        FROM item
        JOIN library
          ON library.id = item.libraryId
          AND library.accountId = item.accountId
        LEFT JOIN mediaProgress
          ON mediaProgress.itemId = item.id
          AND mediaProgress.accountId = item.accountId
          AND mediaProgress.podcastEpisodeId IS NULL
        LEFT JOIN downloadItemRollup
          ON downloadItemRollup.itemId = item.id
        WHERE item.libraryId = ?
          AND item.id <> ?
          AND item.seriesName IS NOT NULL
          AND item.mediaKind <> 'podcast'
          AND \(ItemVisibilityPredicate.sql)
        """,
      arguments: [base.libraryId, base.itemRowId]
    ).map { row in
      Candidate(
        serverItemId: row["serverItemId"], title: row["title"], sortTitle: row["sortTitle"],
        hasAudio: ((row["numAudioFiles"] as Int?) ?? 0) > 0,
        isFinished: row["isFinished"], isAudioDownloaded: row["audioDownloaded"],
        entries: Entry.entries(from: row["seriesName"]))
    }
  }
}
