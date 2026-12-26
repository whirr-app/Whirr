import Foundation
import GRDB
import Testing

@testable import Persistence

// MARK: - Personal tier selection

/// The personal reads pick episode ids first instead of ranking every show's whole history. The
/// ranking query still serves single shows, so it stands as the reference here.
extension SpotlightLibraryReaderTests {
  /// Builds libraries dense in the cases that separate the two selections: tied and missing
  /// dates, hidden rows inside the newest twenty, and old episodes kept by listening state.
  @Test(arguments: 1...12) func personalReadsMatchTheFullRanking(seedValue: UInt64) async throws {
    let seed = try await ReadingSeed.make()
    let other = try await seed.library("other")
    var random = Generator(state: seedValue)
    for show in 0..<6 {
      let id = try seed.item("show-\(show)", .podcast, softDeleted: show == 5)
      if show == 4 { try seed.item("show-4", .podcast, in: other) }
      try await Self.fillServer(seed, show: id, name: show, random: &random)
    }
    for feed in 0..<6 {
      try await Self.fillNative(seed, feed: feed, random: &random)
    }
    let reader = SpotlightLibraryReader(database: seed.database, digester: Probe())
    let account = seed.accountId
    let (server, native) = try await seed.database.readAsync { db in
      let serverArgs: StatementArguments = ["account": account, "ids": nil, "personal": true]
      let nativeArgs: StatementArguments = ["fingerprints": nil, "feed": nil, "personal": true]
      let server = try [SpotlightLibraryReader.serverEpisodes, SpotlightLibraryReader.personalServerEpisodes]
        .map { try reader.episodes(db, sql: $0, arguments: serverArgs) }
      let native = try [SpotlightLibraryReader.nativeEpisodes, SpotlightLibraryReader.personalNativeEpisodes]
        .map { try reader.episodes(db, sql: $0, arguments: nativeArgs) }
      return (server, native)
    }
    #expect(server[0].count > 80)
    #expect(native[0].count > 80)
    #expect(server[0] == server[1])
    #expect(native[0] == native[1])
  }

  @Test func hiddenEpisodesDoNotUseUpANewestPlace() async throws {
    let seed = try await ReadingSeed.make()
    let show = try seed.item("show", .podcast)
    for index in 1...30 {
      try await seed.episode(
        of: show, "e\(index)", title: "Episode", publishedAt: Date(timeIntervalSince1970: Double(index)),
        softDeleted: index > 25)
    }
    let feed = try await Self.feed(seed, 0)
    try await seed.database.writeAsync { db in
      for index in 1...30 {
        let id = try Self.insertEpisode(
          db, feed: feed, key: "n\(index)", title: index > 28 ? "  " : "Episode",
          publishedAt: Date(timeIntervalSince1970: Double(index)))
        if (26...28).contains(index) { try Self.archive(db, id) }
      }
    }
    let rows = try await SpotlightLibraryReader(database: seed.database, digester: Probe())
      .entries(accountID: seed.accountId, personalOnly: true, kinds: [.episode])
    let expected = (6...25).reversed()
    #expect(rows.filter { $0.feedFingerprint == nil }.map(\.episodeID) == expected.map { "e\($0)" })
    #expect(rows.filter { $0.feedFingerprint != nil }.map(\.episodeID) == expected.map { "n\($0)" })
  }

  /// A scan here costs every stored episode on each launch and each new episode.
  @Test func personalReadsNeverScanTheNativeEpisodeTable() async throws {
    let seed = try await ReadingSeed.make()
    let plan = try await seed.database.readAsync { db in
      try Row.fetchAll(
        db,
        sql: "EXPLAIN QUERY PLAN " + SpotlightLibraryReader.personalNativeEpisodes
          + SpotlightLibraryReader.personalFilter,
        arguments: ["fingerprints": nil, "feed": nil, "personal": true]
      ).map { $0["detail"] as String }
    }
    #expect(plan.contains { $0.contains("SEARCH newest USING INDEX index_rssEpisode_on_feed_publishedAt") })
    #expect(
      !plan.contains { $0.hasPrefix("SCAN e") || $0.hasPrefix("SCAN newest") || $0.hasPrefix("SCAN rssEpisode ") })
  }
}

// MARK: - Generated libraries

extension SpotlightLibraryReaderTests {
  /// SplitMix64, so a failing seed reproduces.
  private struct Generator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return z ^ (z >> 31)
    }
  }

  /// Few distinct days, so ties straddle the twentieth place; one in eight has no date.
  private static func date(_ random: inout Generator) -> Date? {
    Int.random(in: 0..<8, using: &random) == 0
      ? nil : Date(timeIntervalSince1970: Double(Int.random(in: 1...12, using: &random)) * 86_400)
  }

  private static func chance(_ percent: Int, _ random: inout Generator) -> Bool {
    Int.random(in: 0..<100, using: &random) < percent
  }

  private static func fillServer(_ seed: ReadingSeed, show: Int64, name: Int, random: inout Generator) async throws {
    for index in 0..<45 {
      let id = try await seed.episode(
        of: show, "s\(name)-\(index)", title: "Episode \(index)", publishedAt: date(&random),
        softDeleted: chance(15, &random))
      if chance(15, &random) {
        try await seed.progress(
          show, episode: id, currentTime: chance(80, &random) ? 30 : 0, isFinished: chance(40, &random),
          localSequence: Int64(index + 1))
      }
      if chance(8, &random) {
        try await seed.download(show, episode: id, state: chance(60, &random) ? .completed : .pending)
      }
      if chance(5, &random) {
        let account = seed.accountId
        try await seed.database.writeAsync { db in
          try db.execute(
            sql: "INSERT INTO listeningQueueEntry (accountId,itemId,podcastEpisodeId,position) VALUES (?,?,?,?)",
            arguments: [account, show, id, id])
        }
      }
    }
  }

  /// Feeds 4 and 5 share a fingerprint, so neither may appear.
  private static func feed(_ seed: ReadingSeed, _ index: Int) async throws -> Int64 {
    try await seed.database.writeAsync { db in
      var record = RSSFeedRecord(
        feedURL: "https://example.org/\(index)", title: "Feed \(index)", subscribedAt: Date(),
        podcastFeedFingerprint: String(repeating: "\(min(index, 4))", count: 64))
      try record.insert(db)
      return record.id!
    }
  }

  private static func insertEpisode(_ db: Database, feed: Int64, key: String, title: String?, publishedAt: Date?)
    throws -> Int64
  {
    var record = RSSEpisodeRecord(
      feedId: feed, identityKey: key, title: title, enclosureURL: "https://example.org/a",
      publishedAt: publishedAt, lastSeenGeneration: 0)
    try record.insert(db)
    return record.id!
  }

  private static func archive(_ db: Database, _ id: Int64) throws {
    try db.execute(
      sql: "INSERT INTO rssEpisodeArchive (episodeId,archivedAt,revision) VALUES (?,?,'test')",
      arguments: [id, Date()])
  }

  private static func fillNative(_ seed: ReadingSeed, feed index: Int, random: inout Generator) async throws {
    let feed = try await feed(seed, index)
    for number in 0..<45 {
      let title: String? = chance(8, &random) ? (chance(50, &random) ? nil : " ") : "Episode \(number)"
      let day = date(&random)
      let archived = chance(12, &random)
      let position: Double? = chance(15, &random) ? (chance(80, &random) ? 30 : 0) : nil
      let finished = chance(40, &random)
      let state: String? = chance(8, &random) ? (chance(60, &random) ? "completed" : "pending") : nil
      let queued = chance(5, &random)
      try await seed.database.writeAsync { db in
        let id = try insertEpisode(db, feed: feed, key: "f\(index)-\(number)", title: title, publishedAt: day)
        if archived { try archive(db, id) }
        if let position {
          try db.execute(
            sql: """
              INSERT INTO rssEpisodeState (episodeId,position,finished,localSequence,updatedAt) VALUES (?,?,?,?,?)
              """, arguments: [id, position, finished, number, Date(timeIntervalSince1970: Double(number))])
        }
        if let state {
          try db.execute(
            sql: """
              INSERT INTO rssDownload (episodeId,state,relativePath,origin,decidedStamp,createdAt,updatedAt)
              VALUES (?,?,?,'manual',?,?,?)
              """, arguments: [id, state, "rss/\(id)", Date(), Date(), Date()])
        }
        if queued {
          try db.execute(
            sql: "INSERT INTO rssListeningQueueEntry (rssEpisodeId,position) VALUES (?,?)", arguments: [id, id])
        }
      }
    }
  }
}
