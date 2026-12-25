import Foundation
import GRDB

extension RSSPodcastReading {
  /// The episode Home's Continue Listening offers for this feed, through the same ranked
  /// candidates (`RSSContinueListeningReading.candidatesSQL`), so the two never disagree. Only the
  /// id is selected: progress ticks move the ranking key but not the winner, and
  /// `removeDuplicates` drops them.
  public func observeContinueEpisodeID(itemId: String) -> AsyncStream<String?> {
    guard let feedId = Self.rssFeedId(from: itemId) else {
      return ObservationBridge.stream(in: database.dbWriter) { _ in nil }
    }
    return ObservationBridge.stream(
      in: database.dbWriter,
      observation:
        ValueObservation
        .tracking { db -> String? in
          let rankedSQL = RSSContinueListeningReading.candidatesSQL(
            extraPredicateSQL: "AND feed.id = ?")
          return try String.fetchOne(
            db,
            sql: """
              WITH candidates AS (
                \(rankedSQL)
              )
              SELECT episodeID FROM candidates WHERE episodeRank = 1
              """,
            arguments: [feedId])
        }
        .removeDuplicates())
  }
}
