import Foundation
import GRDB

extension SpotlightLibraryReader {
  public func indexEntries(accountID: Int64?, changes: Set<LibraryIndexChange>) async throws -> [SpotlightLibraryEntry]
  {
    if changes == [.suggestions] { return [] }
    if changes.contains(.full) { return try await entries(accountID: accountID, personalOnly: true) }
    let libraries = Set(
      changes.compactMap { change -> String? in
        guard case .catalogue(let library) = change else { return nil }
        return library
      })
    let includeNative = await native.isEnabled()
    return try await database.readAsync { db in
      var rows: [SpotlightLibraryEntry] = []
      if let accountID, !libraries.isEmpty {
        let args: StatementArguments = ["account": accountID, "libraries": try Self.json(libraries), "ids": nil]
        rows += try Self.catalogue(db, args, scope: .libraries)
        rows += try Self.peopleAndSeries(db, args, scoped: true)
      }
      if includeNative, changes.contains(.nativeCatalogue) {
        rows += try Self.feeds(db, ["fingerprints": nil, "feed": nil])
      }
      if changes.includesPersonal {
        if let accountID {
          rows += try episodes(
            db, sql: Self.personalServerEpisodes, arguments: ["account": accountID, "ids": nil, "personal": true])
        }
        if includeNative {
          rows += try episodes(
            db, sql: Self.personalNativeEpisodes, arguments: ["fingerprints": nil, "feed": nil, "personal": true])
        }
      }
      return rows
    }
  }
}

extension SpotlightLibraryReader {
  /// A partial pass cannot infer the global Now Playing list from just its changed domains.
  /// Read lightweight progress identities, then apply the same visibility checks as playback.
  public func recentPlayables(accountID: Int64?) async throws -> [SpotlightLibraryEntry] {
    let includeNative = await native.isEnabled()
    let recent = try await database.readAsync { db in
      try Row.fetchAll(
        db,
        sql: """
          SELECT i.serverItemId AS item, e.serverEpisodeId AS episode,
                 COALESCE(p.lastActivityAt,p.serverUpdatedAt) AS activity
          FROM mediaProgress p JOIN item i ON i.id=p.itemId
          JOIN library l ON l.id=i.libraryId
          LEFT JOIN podcastEpisode e ON e.id=p.podcastEpisodeId
          WHERE p.accountId=? AND p.currentTime>0 AND p.isFinished=0 AND i.softDeleted=0
            AND l.isIncluded=1 AND l.softDeleted=0
            AND (p.podcastEpisodeId IS NULL OR e.softDeleted=0)
          UNION ALL
          SELECT ? || e.feedId,e.identityKey,s.updatedAt FROM rssEpisodeState s
            JOIN rssEpisode e ON e.id=s.episodeId
            WHERE ? AND s.position>0 AND s.finished=0
          ORDER BY activity DESC,item,episode
          """, arguments: [accountID, PodcastSourceIdentity.reservedPrefix, includeNative]
      ).map { ($0["item"] as String, $0["episode"] as String?) }
    }
    var result: [SpotlightLibraryEntry] = []
    for (item, episode) in recent {
      try Task.checkCancellation()
      if let row = try await playable(accountID: accountID, itemID: item, episodeID: episode), row.inProgress {
        result.append(row)
        if result.count == 5 { break }
      }
    }
    return result
  }
}
