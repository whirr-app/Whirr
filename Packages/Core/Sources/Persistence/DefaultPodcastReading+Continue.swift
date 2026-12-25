import Foundation
import GRDB

extension DefaultPodcastReading {
  /// The episode Home's Continue Listening offers for this show, through the same ranked
  /// candidates (`DefaultHomeReading.podcastContinueCandidatesSQL`), so the two never disagree.
  /// Only the id is selected: progress ticks move the ranking key but not the winner, and
  /// `removeDuplicates` drops them.
  public func observeContinueEpisodeID(itemId: String) -> AsyncStream<String?> {
    ObservationBridge.stream(
      in: database.dbWriter,
      observation:
        ValueObservation
        .tracking { db -> String? in
          let rankedSQL = DefaultHomeReading.podcastContinueCandidatesSQL(
            extraPredicateSQL: """
              AND progress.itemId = (SELECT id FROM selectedItem)
              AND progress.accountId = (SELECT accountId FROM selectedItem)
              """)
          return try String.fetchOne(
            db,
            sql: """
              WITH selectedItem AS (
                SELECT item.id, item.accountId
                FROM item
                JOIN library
                  ON library.id = item.libraryId
                  AND library.accountId = item.accountId
                WHERE serverItemId = ? AND \(ItemVisibilityPredicate.sql)
                ORDER BY item.accountId, item.id
                LIMIT 1
              ),
              candidates AS (
                \(rankedSQL)
              )
              SELECT episodeID FROM candidates WHERE episodeRank = 1
              """,
            arguments: [itemId])
        }
        .removeDuplicates())
  }
}
