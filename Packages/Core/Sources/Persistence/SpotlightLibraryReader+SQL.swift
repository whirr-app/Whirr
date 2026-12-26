import GRDB

extension SpotlightLibraryReader {
  enum ItemScope { case all, libraries, selected, episodes }

  // Ambiguous server ids must fail before we derive the category. A duplicate ebook must
  // not allow a selection to reach playback as the other library's audiobook.
  // For a partial read, check other visible libraries by (libraryId, serverItemId).
  // Counting just the rows of the requested library would hide duplicate identifiers.
  static func itemsSQL(_ scope: ItemScope) -> String {
    let copies =
      scope == .all
      ? "COUNT(*) OVER (PARTITION BY item.serverItemId)"
      : """
      1 + EXISTS(SELECT 1 FROM library otherLibrary CROSS JOIN item other
        ON other.libraryId=otherLibrary.id AND other.serverItemId=item.serverItemId
        WHERE otherLibrary.accountId=item.accountId AND otherLibrary.isIncluded=1
          AND otherLibrary.softDeleted=0 AND other.softDeleted=0 AND other.id<>item.id)
      """
    // Without planner statistics SQLite otherwise starts at every item in the account.
    let source: String
    switch scope {
    case .all:
      source = "item JOIN library ON library.id=item.libraryId"
    case .libraries, .selected:
      source = """
        library CROSS JOIN item INDEXED BY index_item_on_library_serverItemId
          ON item.libraryId=library.id
        """
    case .episodes:
      source = """
        (SELECT DISTINCT itemId FROM podcastEpisode WHERE accountId=:account) parent
        CROSS JOIN item ON item.id=parent.itemId JOIN library ON library.id=item.libraryId
        """
    }
    return """
      SELECT item.id, item.accountId, library.serverLibraryId, item.serverItemId,
             item.serverUpdatedAt, item.title, item.mediaKind, item.durationSeconds, item.author, item.seriesName,
             item.narratorName, item.numAudioFiles, item.ebookFormat, item.podcastServerEpisodeCount,
             \(copies) AS copies
      FROM \(source)
      WHERE library.accountId = :account AND item.accountId = :account AND \(ItemVisibilityPredicate.sql)
        AND (\(scope == .selected ? "" : ":ids IS NULL OR ")item.serverItemId IN (SELECT value FROM json_each(:ids)))
        \(scope == .libraries ? "AND library.serverLibraryId IN (SELECT value FROM json_each(:libraries))" : "")
      """
  }

  static func catalogueSQL(_ scope: ItemScope) -> String {
    """
    WITH visible AS (\(itemsSQL(scope)))
    SELECT item.*, (\(ItemCategoryPredicate.sql(.ebook))) AS isEbook,
           COALESCE(p.isFinished, 0) AS finished,
           COALESCE(p.currentTime > 0 AND p.isFinished = 0, 0) AS inProgress,
           COALESCE(p.lastActivityAt, p.serverUpdatedAt) AS lastActivity,
           EXISTS(SELECT 1 FROM download d
                  WHERE d.accountId = item.accountId AND d.itemId = item.id
                    AND d.podcastEpisodeId IS NULL AND d.state = 'completed'
                    AND d.mediaKind = 'audio') AS downloaded,
           EXISTS(SELECT 1 FROM listeningQueueEntry q
                  WHERE q.accountId = item.accountId AND q.itemId = item.id
                    AND q.podcastEpisodeId IS NULL) AS queued
    FROM visible item
    LEFT JOIN mediaProgress p ON p.itemId = item.id AND p.accountId = item.accountId
      AND p.podcastEpisodeId IS NULL
    WHERE item.copies = 1 AND \(PodcastCatalogueVisibilityPredicate.sql)
    ORDER BY item.id
    """
  }

  static let serverEpisodes = episodeSQL(.episodes)
  static let selectedEpisodes = episodeSQL(.selected)
  /// The personal tier over every show. Reads each show's newest few through the date index
  /// instead of ranking its whole history; use with `personalFilter`.
  static let personalServerEpisodes = episodeSQL(.episodes, personal: true)
  static let newestPerShow = 20

  /// Every episode the personal filter could keep: each show's newest, then any show's in
  /// progress, queued or downloaded. The filter still decides, so extra ids are harmless.
  private static let personalServerIDs = """
    SELECT e.id FROM visible item CROSS JOIN podcastEpisode e ON e.id IN (
      SELECT newest.id FROM podcastEpisode newest
      WHERE newest.itemId = item.id AND newest.accountId = item.accountId AND newest.softDeleted = 0
      ORDER BY newest.publishedAt DESC, newest.id DESC LIMIT \(newestPerShow))
    -- Name a column of `e`: SQLite reports a table read only by row id as read whole, which
    -- would hide a missing observed column from the coverage test.
    WHERE item.mediaKind = 'podcast' AND e.softDeleted = 0
    UNION SELECT podcastEpisodeId FROM mediaProgress
      WHERE accountId = :account AND podcastEpisodeId IS NOT NULL AND currentTime > 0 AND isFinished = 0
    UNION SELECT podcastEpisodeId FROM listeningQueueEntry
      WHERE accountId = :account AND podcastEpisodeId IS NOT NULL
    UNION SELECT podcastEpisodeId FROM download
      WHERE accountId = :account AND podcastEpisodeId IS NOT NULL AND state = 'completed'
    """

  private static func episodeSQL(_ scope: ItemScope, personal: Bool = false) -> String {
    // CROSS JOIN fixes the order: without planner statistics SQLite may start at every episode.
    let source =
      personal
      ? """
      chosen CROSS JOIN podcastEpisode e ON e.id = chosen.id
        CROSS JOIN visible item ON item.id = e.itemId AND item.accountId = e.accountId
      """
      : "visible item JOIN podcastEpisode e ON e.itemId = item.id AND e.accountId = item.accountId"
    return """
      WITH visible AS MATERIALIZED (\(itemsSQL(scope))), candidates AS (
        \(DefaultHomeReading.podcastContinueCandidatesSQL(
        extraPredicateSQL: "AND progress.accountId = :account AND progress.itemId IN (SELECT id FROM visible)"))
      )\(personal ? ", chosen(id) AS (\(personalServerIDs))" : ""), ranked AS (
        SELECT item.serverUpdatedAt, NULL AS artworkURL, NULL AS feedURL, NULL AS feedID, NULL AS podcastFeedFingerprint, item.serverItemId,
               item.serverLibraryId, item.title AS showTitle,
               e.serverEpisodeId AS episodeID, e.title, e.publishedAt, e.durationSeconds,
               COALESCE(p.isFinished, 0) AS finished,
               COALESCE(p.currentTime > 0 AND p.isFinished = 0, 0) AS inProgress,
               COALESCE(p.lastActivityAt, p.serverUpdatedAt) AS lastActivity,
               -- A join on the CTE plans as a nested loop without planner statistics: episodes x progress.
               COALESCE(e.id IN (SELECT podcastEpisodeRowId FROM candidates WHERE episodeRank = 1), 0) AS winner,
               EXISTS(SELECT 1 FROM download d
                      WHERE d.accountId = item.accountId AND d.itemId = item.id
                        AND d.podcastEpisodeId = e.id AND d.state = 'completed') AS downloaded,
               EXISTS(SELECT 1 FROM listeningQueueEntry q
                      WHERE q.accountId = item.accountId AND q.podcastEpisodeId = e.id) AS queued,
               ROW_NUMBER() OVER (PARTITION BY item.id ORDER BY e.publishedAt DESC, e.id DESC) AS recency
        FROM \(source)
        LEFT JOIN mediaProgress p ON p.itemId = item.id AND p.accountId = item.accountId
          AND p.podcastEpisodeId = e.id
        WHERE item.copies = 1 AND item.mediaKind = 'podcast' AND e.softDeleted = 0
          AND \(PodcastCatalogueVisibilityPredicate.sql)
      )
      """
  }

  static let feedsSQL = """
    SELECT id, podcastFeedFingerprint, title, author, artworkURL, feedURL,
           COUNT(*) OVER (PARTITION BY podcastFeedFingerprint) AS copies
    FROM rssFeed WHERE podcastFeedFingerprint IS NOT NULL AND length(trim(title)) > 0
      AND (:fingerprints IS NULL OR podcastFeedFingerprint IN (SELECT value FROM json_each(:fingerprints)))
    """

  static let nativeEpisodes = nativeSQL()
  /// The native counterpart of `personalServerEpisodes`; use with `personalFilter`.
  static let personalNativeEpisodes = nativeSQL(personal: true)

  /// Shared by the ranking and the newest pick: an ineligible episode must not use up a place.
  private static func nativeEligible(_ episode: String) -> String {
    """
    length(trim(\(episode).title)) > 0
      AND NOT EXISTS (SELECT 1 FROM rssEpisodeArchive a WHERE a.episodeId = \(episode).id AND a.archivedAt IS NOT NULL)
    """
  }

  private static let personalNativeIDs = """
    SELECT e.id FROM feeds f CROSS JOIN rssEpisode e ON e.id IN (
      SELECT newest.id FROM rssEpisode newest
      WHERE newest.feedId = f.id AND \(nativeEligible("newest"))
      ORDER BY newest.publishedAt DESC, newest.id DESC LIMIT \(newestPerShow))
    UNION SELECT episodeId FROM rssEpisodeState WHERE position > 0 AND finished = 0
    UNION SELECT rssEpisodeId FROM rssListeningQueueEntry
    UNION SELECT episodeId FROM rssDownload WHERE state = 'completed'
    """

  private static func nativeSQL(personal: Bool = false) -> String {
    let source =
      personal
      ? "chosen CROSS JOIN rssEpisode e ON e.id = chosen.id CROSS JOIN feeds f ON f.id = e.feedId"
      : "feeds f JOIN rssEpisode e ON e.feedId = f.id"
    return """
      WITH feeds AS (\(feedsSQL)), candidates AS (
        \(RSSContinueListeningReading.candidatesSQL())
      )\(personal ? ", chosen(id) AS (\(personalNativeIDs))" : ""), ranked AS (
        SELECT NULL AS serverUpdatedAt, f.artworkURL, f.feedURL, f.id AS feedID, f.podcastFeedFingerprint, NULL AS serverItemId, NULL AS serverLibraryId,
               f.title AS showTitle, e.identityKey AS episodeID, e.title, e.publishedAt,
               \(RSSDownloadDurationStore.preferredDurationSQL(episode: "e", download: "d")) AS durationSeconds,
               COALESCE(s.finished, 0) AS finished,
               COALESCE(s.position > 0 AND s.finished = 0, 0) AS inProgress,
               s.updatedAt AS lastActivity, c.episodeRank IS NOT NULL AS winner,
               COALESCE(d.state = 'completed', 0) AS downloaded,
               EXISTS(SELECT 1 FROM rssListeningQueueEntry q WHERE q.rssEpisodeId = e.id) AS queued,
               ROW_NUMBER() OVER (PARTITION BY f.id ORDER BY e.publishedAt DESC, e.id DESC) AS recency
        FROM \(source)
        LEFT JOIN rssEpisodeState s ON s.episodeId = e.id
        LEFT JOIN rssDownload d ON d.episodeId = e.id
        LEFT JOIN candidates c ON c.feedID = f.id AND c.episodeID = e.identityKey AND c.episodeRank = 1
        WHERE f.copies = 1 AND (:feed IS NULL OR f.id = :feed) AND \(nativeEligible("e"))
      )
      """
  }

  static let personalFilter = """

    SELECT * FROM ranked
    WHERE :personal = 0 OR recency <= \(newestPerShow) OR inProgress OR queued OR downloaded
    ORDER BY serverItemId, feedID, recency
    """
}
