import Foundation
import GRDB

/// Candidate query and atomic claim boundary for the storage ceiling. Owns records and
/// protection predicates; never touches files, adapter tasks or scheduling.
public struct StorageEvictionStore: Sendable {
  private let database: AppDatabase
  /// `nil` means no Audiobookshelf account: the union skips that half, so eviction selects and
  /// claims device-owned RSS rows only.
  private let accountId: Int64?
  private let activeRSSExclusionProvider: @Sendable () -> Set<Int64>

  public init(
    database: AppDatabase, accountId: Int64?, activeRSSEpisodeIDs: Set<Int64> = [],
    activeRSSExclusionProvider: @escaping @Sendable () -> Set<Int64> = { [] }
  ) {
    self.database = database
    self.accountId = accountId
    self.activeRSSExclusionProvider = {
      activeRSSEpisodeIDs.union(activeRSSExclusionProvider())
    }
  }

  /// Returns one candidate per audiobook or podcast-episode identity, in eviction order.
  public func fetchCandidates() async throws -> [StorageEvictionCandidate] {
    try await database.readAsync { db in
      try Self.fetchUnionCandidates(
        db, accountId: self.accountId, activeRSSExclusionIDs: self.activeRSSExclusionProvider())
    }
  }

  /// Selects identities until `targetBytes` of completed-byte candidates are covered, then
  /// revalidates all protections and marks every non-ebook row of those identities `.deleting` in
  /// this same write transaction. The returned rows are pre-mark, source-qualified snapshots,
  /// including the exact bytes that the caller may report as claimed.
  public func claimUnion(targetBytes: Int64) async throws -> [StorageEvictionClaimedRow] {
    guard targetBytes > 0 else { return [] }
    return try await database.writeAsync { db in
      let candidates = try Self.fetchUnionCandidates(
        db, accountId: self.accountId, activeRSSExclusionIDs: self.activeRSSExclusionProvider())
      var selected: [StorageEvictionCandidate] = []
      var projected: Int64 = 0
      for candidate in candidates {
        selected.append(candidate)
        projected += candidate.byteTotal
        if projected >= targetBytes { break }
      }
      var result: [StorageEvictionClaimedRow] = []
      for candidate in selected {
        if candidate.source == .rss {
          guard let id = candidate.downloadId,
            var row = try RSSDownloadRecord.fetchOne(db, key: id), row.state != .deleting,
            RSSDownloadStore.legalTransitions[row.state]?.contains(.deleting) == true
          else { continue }
          let snapshot = StorageEvictionClaimedRow(
            identity: candidate.identity, downloadId: id, podcastEpisodeId: candidate.podcastEpisodeId,
            bytes: row.actualBytes, state: row.state, holdReason: row.holdReason?.rawValue)
          row.state = .deleting
          row.holdReason = nil
          row.errorCode = nil
          try row.update(db)
          result.append(snapshot)
        } else if let accountId = self.accountId {
          let rows = try Self.downloadRows(db, accountId: accountId, identity: candidate.identity)
          for var row in rows {
            guard let id = row.id, DownloadStore.legalTransitions[row.state]?.contains(.deleting) == true else {
              continue
            }
            let snapshot = StorageEvictionClaimedRow(
              identity: candidate.identity, downloadId: id, podcastEpisodeId: row.podcastEpisodeId,
              bytes: row.receivedBytes, state: row.state, holdReason: row.holdReason?.rawValue)
            row.state = .deleting
            row.holdReason = nil
            row.errorCategory = nil
            try row.update(db)
            result.append(snapshot)
          }
        }
      }
      return result
    }
  }

  // MARK: - Candidate query

  private struct RawCandidate {
    let itemId: Int64
    let podcastEpisodeId: Int64?
    let isFinished: Bool
    let lastActivityAt: Date?
    let byteTotal: Int64
    let isTombstoned: Bool
    let episodeRank: Int?
    let global: PodcastGlobalSettings
    let showOverride: PodcastShowAutoDownloadOverride
    let showKeepLatestOverride: Int?
    let showDeleteAfterPlayedOverride: Bool?
    let showEnabledAt: Date?
  }

  private static func fetchUnionCandidates(
    _ db: Database, accountId: Int64?, activeRSSExclusionIDs: Set<Int64>
  ) throws -> [StorageEvictionCandidate] {
    let abs = try accountId.map { try fetchCandidates(db, accountId: $0) } ?? []
    let rss = try fetchRSSCandidates(db, activeRSSExclusionIDs: activeRSSExclusionIDs)
    return (abs + rss).sorted { lhs, rhs in
      let l = [
        lhs.isTombstoned ? 0 : 1, lhs.isFinished ? 0 : 1,
        lhs.lastActivityAt == nil ? 1 : 0,
      ]
      let r = [
        rhs.isTombstoned ? 0 : 1, rhs.isFinished ? 0 : 1,
        rhs.lastActivityAt == nil ? 1 : 0,
      ]
      if l != r { return l.lexicographicallyPrecedes(r) }
      switch (lhs.lastActivityAt, rhs.lastActivityAt) {
      case (let left?, let right?) where left != right: return left < right
      case (nil, nil): break
      case (nil, _?): return false
      case (_?, nil): return true
      default: break
      }
      if lhs.itemId != rhs.itemId { return lhs.itemId < rhs.itemId }
      if lhs.podcastEpisodeId != rhs.podcastEpisodeId {
        return (lhs.podcastEpisodeId ?? 0) < (rhs.podcastEpisodeId ?? 0)
      }
      return lhs.source.rawValue < rhs.source.rawValue
    }
  }

  private static func fetchRSSCandidates(
    _ db: Database, activeRSSExclusionIDs: Set<Int64>
  ) throws -> [StorageEvictionCandidate] {
    let nativeKeepLatest = try NativePodcastSettingsRecord.fetchOne(db, key: 1)?.keepLatestCount ?? 3
    let rows = try Row.fetchAll(
      db,
      sql: """
        WITH episodeRanks AS (
          SELECT id AS episodeId,
                 ROW_NUMBER() OVER (
                   PARTITION BY feedId ORDER BY publishedAt DESC, id ASC
                 ) AS episodeRank
          FROM rssEpisode
        )
        SELECT download.id AS downloadId, download.episodeId AS episodeId,
               download.actualBytes AS actualBytes, download.state AS downloadState,
               download.holdReason AS holdReason, episode.feedId AS feedId,
               episode.publishedAt AS publishedAt, COALESCE(state.finished, 0) AS isFinished,
               state.updatedAt AS lastActivityAt, settings.keepLatest AS keepLatest,
               episodeRanks.episodeRank AS episodeRank,
               (episode.lastSeenGeneration != feed.refreshGeneration) AS isTombstoned
        FROM rssDownload AS download
        JOIN rssEpisode AS episode ON episode.id = download.episodeId
        JOIN episodeRanks ON episodeRanks.episodeId = episode.id
        JOIN rssFeed AS feed ON feed.id = episode.feedId
        LEFT JOIN rssEpisodeState AS state ON state.episodeId = episode.id
        LEFT JOIN rssFeedSettings AS settings ON settings.feedId = episode.feedId
        WHERE download.state != ? AND download.state = ?
          AND NOT EXISTS (
            SELECT 1 FROM rssListeningQueueEntry q
            WHERE q.rssEpisodeId = episode.id
          )
          -- An unfinished episode a smart list claimed. Without this the ceiling evicts
          -- what the list just requested and the next pass requests it again.
          AND NOT (
            COALESCE(state.finished, 0) = 0
            AND EXISTS (
              SELECT 1 FROM smartListDownloadClaim AS claim
              WHERE claim.itemID = 'rss:' || episode.feedId
                AND claim.episodeID = episode.identityKey
            )
          )
        ORDER BY episode.feedId, episode.publishedAt DESC, episode.id ASC
        """,
      arguments: [
        DownloadState.deleting.rawValue, DownloadState.completed.rawValue,
      ])

    var ranks: [Int64: Int] = [:]
    var result: [StorageEvictionCandidate] = []
    for row in rows {
      let episodeId: Int64 = row["episodeId"]
      if activeRSSExclusionIDs.contains(episodeId) { continue }
      let feedId: Int64 = row["feedId"]
      ranks[feedId, default: 0] += 1
      let keepLatest: Int = row["keepLatest"] ?? nativeKeepLatest
      let episodeRank: Int = row["episodeRank"] ?? ranks[feedId]!
      guard keepLatest == 0 || episodeRank > keepLatest else { continue }
      result.append(
        StorageEvictionCandidate(
          itemId: feedId, podcastEpisodeId: episodeId,
          isFinished: (row["isFinished"] as Int64? ?? 0) != 0,
          lastActivityAt: row["lastActivityAt"], byteTotal: row["actualBytes"],
          isTombstoned: (row["isTombstoned"] as Bool?) ?? false,
          source: .rss, downloadId: row["downloadId"]))
    }
    return result
  }

  private static func fetchCandidates(
    _ db: Database, accountId: Int64
  ) throws -> [StorageEvictionCandidate] {
    let rows = try candidateRows(db, accountId: accountId)
    return rows.map(decodeCandidate).compactMap(evictableCandidate)
  }

  private static func decodeCandidate(_ row: Row) -> RawCandidate {
    RawCandidate(
      itemId: row["itemId"],
      podcastEpisodeId: row["podcastEpisodeId"],
      isFinished: row["isFinished"],
      lastActivityAt: row["lastActivityAt"],
      byteTotal: row["completedBytes"],
      isTombstoned: row["isTombstoned"],
      episodeRank: row["episodeRank"],
      global: PodcastGlobalSettings(
        autoDownloadEnabled: row["globalAutoDownloadEnabled"],
        keepLatestCount: row["globalKeepLatestCount"],
        deleteAfterPlayed: row["globalDeleteAfterPlayed"],
        allowCellularAutoDownload: false,
        enabledAt: row["globalEnabledAt"]),
      showOverride: PodcastShowAutoDownloadOverride.parse(
        row["showAutoDownloadOverride"]),
      showKeepLatestOverride: row["showKeepLatestOverride"],
      showDeleteAfterPlayedOverride: row["showDeleteAfterPlayedOverride"],
      showEnabledAt: row["showEnabledAt"])
  }

  private static func evictableCandidate(_ raw: RawCandidate) -> StorageEvictionCandidate? {
    let effective = PodcastEffectiveSettingsResolver.resolve(
      global: raw.global,
      showOverride: raw.showOverride,
      showKeepLatestOverride: raw.showKeepLatestOverride,
      showDeleteAfterPlayedOverride: raw.showDeleteAfterPlayedOverride,
      showEnabledAt: raw.showEnabledAt)
    let isInsideKeepLatestWindow =
      raw.podcastEpisodeId != nil
      && effective.isEnabled
      && effective.keepLatestCount != 0
      && raw.episodeRank.map { $0 <= effective.keepLatestCount } == true
    guard isInsideKeepLatestWindow == false else { return nil }
    return StorageEvictionCandidate(
      itemId: raw.itemId,
      podcastEpisodeId: raw.podcastEpisodeId,
      isFinished: raw.isFinished,
      lastActivityAt: raw.lastActivityAt,
      byteTotal: raw.byteTotal,
      isTombstoned: raw.isTombstoned)
  }

  private static func downloadRows(
    _ db: Database, accountId: Int64, identity: StorageEvictionIdentity
  ) throws -> [DownloadRecord] {
    if let episodeId = identity.podcastEpisodeId {
      return try DownloadRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM download
          WHERE accountId = ? AND itemId = ? AND podcastEpisodeId = ?
            AND state != ? AND mediaKind != ?
          ORDER BY id ASC
          """,
        arguments: [
          accountId, identity.itemId, episodeId, DownloadState.deleting.rawValue,
          DownloadMediaKind.ebook.rawValue,
        ])
    }
    return try DownloadRecord.fetchAll(
      db,
      sql: """
        SELECT * FROM download
        WHERE accountId = ? AND itemId = ? AND podcastEpisodeId IS NULL
          AND state != ? AND mediaKind != ?
        ORDER BY id ASC
        """,
      arguments: [
        accountId, identity.itemId, DownloadState.deleting.rawValue,
        DownloadMediaKind.ebook.rawValue,
      ])
  }
}

extension StorageEvictionStore: StorageEvictionClaiming {}
