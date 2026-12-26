import Foundation
import GRDB

public struct SpotlightLibraryReader: Sendable {
  let database: AppDatabase
  public let native: any NativePodcastSubscriptionsReading
  private let digester: any SpotlightEpisodeDigesting

  public init(
    database: AppDatabase, digester: any SpotlightEpisodeDigesting,
    native: any NativePodcastSubscriptionsReading = NoOpNativePodcastSubscriptionsReading()
  ) {
    self.native = native
    self.database = database
    self.digester = digester
  }

  /// Nil filters select the whole source, empty sets omit it. Only episodes are personal-tier
  /// filtered. `kinds` skips the statements that cannot produce them; `episodeIDs` narrows server
  /// episodes to those ids instead of whole shows. Batch read under a single snapshot so a follow
  /// or account switch cannot mix ids.
  public func entries(
    accountID: Int64?, personalOnly: Bool, itemIDs: Set<String>? = nil,
    feedFingerprints: Set<String>? = nil, kinds: Set<SpotlightLibraryEntry.Kind>? = nil,
    episodeIDs: Set<String>? = nil
  ) async throws -> [SpotlightLibraryEntry] {
    try await read(
      accountID: accountID, personalOnly: personalOnly, itemIDs: itemIDs,
      feedFingerprints: feedFingerprints, feedID: nil, kinds: kinds, episodeIDs: episodeIDs)
  }

  /// Every row of one title, a show with all its episodes: playing a show picks among them.
  public func entries(accountID: Int64?, itemID: String) async throws -> [SpotlightLibraryEntry] {
    guard let identity = PodcastSourceIdentity(itemId: itemID) else { return [] }
    if let feedID = identity.rssFeedId {
      return try await read(
        accountID: accountID, personalOnly: false, itemIDs: [], feedFingerprints: nil, feedID: feedID, kinds: nil,
        episodeIDs: nil)
    }
    return try await entries(
      accountID: accountID, personalOnly: false, itemIDs: [itemID], feedFingerprints: [])
  }

  /// The one book or episode row for a playing identity, without projecting the rest of its show.
  public func playable(accountID: Int64?, itemID: String, episodeID: String?) async throws
    -> SpotlightLibraryEntry?
  {
    guard let identity = PodcastSourceIdentity(itemId: itemID) else { return nil }
    let includeNative = identity.rssFeedId == nil ? false : await native.isEnabled()
    let matches = try Self.json(Set(episodeID.map { [$0] } ?? []))
    let rows = try await database.readAsync { db -> [SpotlightLibraryEntry] in
      if let feedID = identity.rssFeedId {
        guard includeNative, episodeID != nil else { return [] }
        return try episodes(
          db, sql: Self.nativeEpisodes, arguments: ["fingerprints": nil, "feed": feedID, "matches": matches],
          filter: Self.matchFilter)
      }
      guard let accountID else { return [] }
      let args: StatementArguments = ["account": accountID, "ids": try Self.json([itemID])]
      guard episodeID != nil else {
        return try Self.catalogue(db, args, scope: .selected)
      }
      return try episodes(
        db, sql: Self.selectedEpisodes, arguments: args + ["matches": matches], filter: Self.matchFilter)
    }
    return rows.first { row in
      row.itemID == itemID && row.episodeID == episodeID && (row.kind == .book || row.kind == .episode)
    }
  }

  private func read(
    accountID: Int64?, personalOnly: Bool, itemIDs: Set<String>?, feedFingerprints: Set<String>?,
    feedID: Int64?, kinds: Set<SpotlightLibraryEntry.Kind>?, episodeIDs: Set<String>?
  ) async throws -> [SpotlightLibraryEntry] {
    let matches = try Self.json(episodeIDs)
    let includeNative = await native.isEnabled()
    let wanted = kinds ?? Set(SpotlightLibraryEntry.Kind.allCases)
    let rows = try await database.readAsync { db in
      var result: [SpotlightLibraryEntry] = []
      if let accountID, itemIDs?.isEmpty != true {
        let args: StatementArguments = ["account": accountID, "ids": try Self.json(itemIDs)]
        if !wanted.isDisjoint(with: [.book, .ebook, .show]) {
          result += try Self.catalogue(db, args, scope: itemIDs == nil ? .all : .selected)
        }
        if !wanted.isDisjoint(with: [.author, .series]) { result += try Self.peopleAndSeries(db, args) }
        let episodeSQL = itemIDs == nil ? Self.serverEpisodes : Self.selectedEpisodes
        if let matches, wanted.contains(.episode) {
          result += try episodes(
            db, sql: episodeSQL, arguments: args + ["matches": matches], filter: Self.matchFilter)
        } else if wanted.contains(.episode) {
          let sql = personalOnly && itemIDs == nil ? Self.personalServerEpisodes : episodeSQL
          result += try episodes(db, sql: sql, arguments: args + ["personal": personalOnly])
        }
      }
      if includeNative, feedFingerprints?.isEmpty != true {
        let args: StatementArguments = ["fingerprints": try Self.json(feedFingerprints), "feed": feedID]
        if wanted.contains(.show) { result += try Self.feeds(db, args) }
        if wanted.contains(.episode) {
          let sql = personalOnly ? Self.personalNativeEpisodes : Self.nativeEpisodes
          result += try episodes(db, sql: sql, arguments: args + ["personal": personalOnly])
        }
      }
      return result
    }
    guard let kinds else { return rows }
    return rows.filter { kinds.contains($0.kind) }
  }

  /// json_each keeps one bind variable even for a system request containing thousands of ids.
  static func json(_ ids: Set<String>?) throws -> String? {
    try ids.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
  }

  static func peopleAndSeries(_ db: Database, _ args: StatementArguments, scoped: Bool = false) throws
    -> [SpotlightLibraryEntry]
  {
    try Row.fetchAll(
      db,
      sql: """
        SELECT library.serverLibraryId, entity.kind, entity.name, entity.serverEntityId, entity.bookCount
        FROM libraryEntityIndex entity JOIN library ON library.id = entity.libraryId
        WHERE library.accountId = :account AND library.isIncluded = 1 AND library.softDeleted = 0
          \(scoped ? "AND library.serverLibraryId IN (SELECT value FROM json_each(:libraries))" : "")
          AND (:ids IS NULL OR entity.serverEntityId IN (SELECT value FROM json_each(:ids)))
        ORDER BY library.id, entity.kind, entity.serverEntityId
        """, arguments: args
    ).compactMap { row in
      guard let kind = SpotlightLibraryEntry.Kind(rawValue: row["kind"]),
        kind == .author || kind == .series
      else { return nil }
      return SpotlightLibraryEntry(
        kind: kind, title: row["name"], itemID: row["serverEntityId"],
        libraryID: row["serverLibraryId"], bookCount: row["bookCount"])
    }
  }

  static func catalogue(_ db: Database, _ args: StatementArguments, scope: ItemScope = .all) throws
    -> [SpotlightLibraryEntry]
  {
    try Row.fetchAll(db, sql: Self.catalogueSQL(scope), arguments: args).map { row in
      let isEbook: Bool = row["isEbook"]
      return SpotlightLibraryEntry(
        kind: row["mediaKind"] as String == "podcast" ? .show : isEbook ? .ebook : .book,
        title: row["title"], itemID: row["serverItemId"], libraryID: row["serverLibraryId"],
        author: row["author"], narrator: row["narratorName"], series: row["seriesName"],
        duration: row["durationSeconds"], inProgress: row["inProgress"],
        downloaded: row["downloaded"], queued: row["queued"], finished: row["finished"],
        lastActivity: row["lastActivity"], serverUpdatedAt: row["serverUpdatedAt"])
    }
  }

  static func feeds(_ db: Database, _ args: StatementArguments) throws
    -> [SpotlightLibraryEntry]
  {
    try Row.fetchAll(
      db,
      sql: """
        WITH feeds AS (\(Self.feedsSQL))
        SELECT * FROM feeds WHERE copies = 1 AND (:feed IS NULL OR id = :feed) ORDER BY id
        """, arguments: args
    ).compactMap { row in
      guard let id = PodcastSourceIdentity.rss(feedId: row["id"]) else { return nil }
      return SpotlightLibraryEntry(
        kind: .show, title: row["title"], itemID: id.itemId,
        feedFingerprint: row["podcastFeedFingerprint"], author: row["author"],
        artworkURL: (row["artworkURL"] as String?).flatMap { URL(string: $0) },
        feedURL: (row["feedURL"] as String?).flatMap { URL(string: $0) })
    }
  }

  func episodes(_ db: Database, sql: String, arguments: StatementArguments, filter: String = Self.personalFilter) throws
    -> [SpotlightLibraryEntry]
  {
    try Row.fetchAll(db, sql: sql + filter, arguments: arguments).compactMap { row in
      let feedID: Int64? = row["feedID"]
      let itemID = feedID.flatMap { PodcastSourceIdentity.rss(feedId: $0)?.itemId }
      guard let itemID = itemID ?? (row["serverItemId"] as String?) else { return nil }
      let key: String = row["episodeID"]
      return SpotlightLibraryEntry(
        kind: .episode, title: row["title"], itemID: itemID, libraryID: row["serverLibraryId"],
        episodeID: key, feedFingerprint: row["podcastFeedFingerprint"],
        episodeDigest: feedID == nil ? nil : digester.episodeDigest(identityKey: key),
        showTitle: row["showTitle"], publishedAt: row["publishedAt"], duration: row["durationSeconds"],
        inProgress: row["inProgress"], downloaded: row["downloaded"], queued: row["queued"],
        finished: row["finished"], lastActivity: row["lastActivity"], continueEpisode: row["winner"],
        serverUpdatedAt: row["serverUpdatedAt"],
        artworkURL: (row["artworkURL"] as String?).flatMap { URL(string: $0) },
        feedURL: (row["feedURL"] as String?).flatMap { URL(string: $0) })
    }
  }
}
