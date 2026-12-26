import GRDB

extension StorageEvictionStore {
  static func candidateRows(_ db: Database, accountId: Int64) throws -> [Row] {
    try Row.fetchAll(
      db,
      sql: candidateSQL,
      arguments: [
        accountId,
        DownloadState.completed.rawValue,
        DownloadState.completed.rawValue,
        accountId,
        DownloadState.deleting.rawValue,
        DownloadMediaKind.ebook.rawValue,
        DownloadState.pending.rawValue,
        DownloadState.downloading.rawValue,
        DownloadState.paused.rawValue,
        DownloadState.pausedAuth.rawValue,
        DownloadState.interrupted.rawValue,
        PlaybackSessionState.active.rawValue,
      ])
  }

  private static let candidateSQL = """
    WITH episodeRank AS (
      SELECT
        id AS episodeId,
        ROW_NUMBER() OVER (
          PARTITION BY itemId
          ORDER BY publishedAt DESC, serverEpisodeId ASC
        ) AS episodeRank
      FROM podcastEpisode
      WHERE accountId = ? AND softDeleted = 0
    ), downloadIdentity AS (
      SELECT
        accountId,
        itemId,
        podcastEpisodeId,
        SUM(CASE WHEN state = ? THEN receivedBytes ELSE 0 END) AS completedBytes,
        MAX(CASE WHEN state = ? THEN 1 ELSE 0 END) AS hasCompleted
      FROM download
      WHERE accountId = ?
        AND state != ?
        AND mediaKind != ?
      GROUP BY accountId, itemId, podcastEpisodeId
    )
    SELECT
      identity.itemId AS itemId,
      identity.podcastEpisodeId AS podcastEpisodeId,
      identity.completedBytes AS completedBytes,
      COALESCE(progress.isFinished, 0) AS isFinished,
      progress.lastActivityAt AS lastActivityAt,
      COALESCE(episode.softDeleted, 0) AS isTombstoned,
      episodeRank.episodeRank AS episodeRank,
      COALESCE(globalSettings.autoDownloadEnabled, 0) AS globalAutoDownloadEnabled,
      COALESCE(globalSettings.keepLatestCount, 3) AS globalKeepLatestCount,
      COALESCE(globalSettings.deleteAfterPlayed, 0) AS globalDeleteAfterPlayed,
      globalSettings.enabledAt AS globalEnabledAt,
      COALESCE(showSettings.autoDownloadOverride, 'inherit') AS showAutoDownloadOverride,
      showSettings.keepLatestOverride AS showKeepLatestOverride,
      showSettings.deleteAfterPlayedOverride AS showDeleteAfterPlayedOverride,
      showSettings.enabledAt AS showEnabledAt
    FROM downloadIdentity AS identity
    JOIN item
      ON item.id = identity.itemId
      AND item.accountId = identity.accountId
    LEFT JOIN podcastEpisode AS episode
      ON episode.id = identity.podcastEpisodeId
      AND episode.itemId = identity.itemId
      AND episode.accountId = identity.accountId
    LEFT JOIN episodeRank
      ON episodeRank.episodeId = identity.podcastEpisodeId
    LEFT JOIN mediaProgress AS progress
      ON progress.accountId = identity.accountId
      AND progress.itemId = identity.itemId
      AND (
        (identity.podcastEpisodeId IS NULL AND progress.podcastEpisodeId IS NULL)
        OR (
          identity.podcastEpisodeId IS NOT NULL
          AND progress.podcastEpisodeId = identity.podcastEpisodeId
        )
      )
    LEFT JOIN podcastSettings AS globalSettings
      ON globalSettings.accountId = identity.accountId
    LEFT JOIN podcastShowSettings AS showSettings
      ON showSettings.accountId = identity.accountId
      AND showSettings.itemId = identity.itemId
    WHERE identity.hasCompleted = 1
      AND NOT EXISTS (
        SELECT 1
        FROM download AS inFlight
        WHERE inFlight.accountId = identity.accountId
          AND inFlight.itemId = identity.itemId
          AND (
            (
              identity.podcastEpisodeId IS NULL
              AND inFlight.podcastEpisodeId IS NULL
            )
            OR (
              identity.podcastEpisodeId IS NOT NULL
              AND inFlight.podcastEpisodeId = identity.podcastEpisodeId
            )
          )
          AND inFlight.state IN (?, ?, ?, ?, ?)
          -- A Wi-Fi-held supplement PDF must not pin its audiobook on disk.
          AND \(DownloadMediaKind.itemMediaSQL("inFlight"))
      )
      AND NOT EXISTS (
        SELECT 1
        FROM playbackSession AS playing
        WHERE playing.accountId = identity.accountId
          AND playing.state = ?
          AND (
            (
              identity.podcastEpisodeId IS NULL
              AND playing.itemId = identity.itemId
              AND playing.podcastEpisodeId IS NULL
            )
            OR (
              identity.podcastEpisodeId IS NOT NULL
              AND playing.podcastEpisodeId = identity.podcastEpisodeId
            )
          )
      )
      AND NOT EXISTS (
        SELECT 1
        FROM listeningQueueEntry AS queued
        WHERE queued.accountId = identity.accountId
          AND (
            (
              identity.podcastEpisodeId IS NULL
              AND queued.itemId = identity.itemId
              AND queued.podcastEpisodeId IS NULL
            )
            OR (
              identity.podcastEpisodeId IS NOT NULL
              AND queued.podcastEpisodeId = identity.podcastEpisodeId
            )
          )
      )
      -- An unfinished member of a stored pinned list. Without this the pin's
      -- reconciler would re-request what the ceiling had just evicted, indefinitely.
      AND NOT (
        COALESCE(progress.isFinished, 0) = 0
        AND EXISTS (
          SELECT 1
          FROM pinnedList AS pin
          JOIN library AS pinLibrary
            ON pinLibrary.accountId = pin.accountId
            AND pinLibrary.serverLibraryId = pin.serverLibraryId
            AND pinLibrary.softDeleted = 0 AND pinLibrary.isIncluded = 1
          JOIN libraryCollection AS pinList
            ON pinList.libraryId = pinLibrary.id
            AND pinList.kind = pin.kind AND pinList.serverId = pin.serverId
          JOIN libraryCollectionMember AS pinMember ON pinMember.collectionId = pinList.id
          WHERE pin.accountId = identity.accountId
            AND pinList.libraryId = item.libraryId
            AND pinMember.serverItemId = item.serverItemId
            AND (
              (identity.podcastEpisodeId IS NULL AND pinMember.serverEpisodeId IS NULL)
              OR (
                identity.podcastEpisodeId IS NOT NULL
                AND pinMember.serverEpisodeId = episode.serverEpisodeId
              )
            )
        )
      )
      -- An unfinished episode a smart list claimed, for the same reason.
      AND NOT (
        COALESCE(progress.isFinished, 0) = 0
        AND identity.podcastEpisodeId IS NOT NULL
        AND EXISTS (
          SELECT 1
          FROM smartListDownloadClaim AS claim
          WHERE claim.accountId = identity.accountId
            AND claim.itemID = item.serverItemId
            AND claim.episodeID = episode.serverEpisodeId
        )
      )
      -- The newest next-in-series claim while its book is unfinished. Claims are one-shot, so
      -- an evicted successor would never return. Only the newest is held, so an abandoned
      -- series does not pin its sequel forever. A claim that names itself as its base is a
      -- removal by hand and protects nothing.
      AND NOT (
        COALESCE(progress.isFinished, 0) = 0
        AND identity.podcastEpisodeId IS NULL
        AND EXISTS (
          SELECT 1
          FROM seriesSuccessorDownloadClaim AS seriesClaim
          WHERE seriesClaim.accountId = identity.accountId
            AND seriesClaim.serverItemId = item.serverItemId
            AND seriesClaim.baseServerItemId <> seriesClaim.serverItemId
            AND seriesClaim.claimedAt = (
              SELECT MAX(newest.claimedAt)
              FROM seriesSuccessorDownloadClaim AS newest
              WHERE newest.accountId = identity.accountId
            )
        )
      )
    ORDER BY
      isTombstoned DESC,
      isFinished DESC,
      (lastActivityAt IS NULL) ASC,
      lastActivityAt ASC,
      itemId ASC,
      podcastEpisodeId ASC
    """
}
