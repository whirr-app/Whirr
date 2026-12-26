import Foundation
import GRDB
import Testing

@testable import Persistence

@Suite struct SpotlightLibraryReaderTests {
  struct Probe: SpotlightEpisodeDigesting {
    func episodeDigest(identityKey: String) -> String { identityKey == "primary" ? "match" : "miss" }
  }

  @Test func catalogueOnlyAdmitsUnambiguousTitlesInIncludedLibraries() async throws {
    let seed = try await ReadingSeed.make()
    try seed.item("ebook", .ebook)
    try seed.item("deleted", softDeleted: true)
    let second = try await seed.library("second")
    try seed.item("duplicate")
    try seed.item("duplicate", in: second)
    try seed.item("book", author: "N", seriesName: "S", narratorName: "A")
    let reader = SpotlightLibraryReader(database: seed.database, digester: Probe())
    let rows = try await reader.entries(accountID: seed.accountId, personalOnly: true)
    #expect(rows.map(\.itemID) == ["ebook", "book"])
    #expect(rows.map(\.kind) == [.ebook, .book])
    #expect(rows.last?.narrator == "A")
    #expect(try await reader.indexEntries(accountID: seed.accountId, changes: [.catalogue("lib1")]) == rows)
    #expect(try await reader.entries(accountID: nil, personalOnly: true).isEmpty)
    #expect(try await reader.entries(accountID: seed.accountId + 1, personalOnly: false).isEmpty)
    try await seed.database.writeAsync { db in
      try db.execute(sql: "UPDATE library SET isIncluded = 0 WHERE id = ?", arguments: [second])
    }
    let single = try await reader.entries(accountID: seed.accountId, itemID: "duplicate")
    #expect(single.map(\.libraryID) == ["lib1"])
  }

  /// The index offers a book without audio, but nothing that plays may be handed one.
  @Test func ebooksAreListedButNeverPlayable() async throws {
    let seed = try await ReadingSeed.make()
    try seed.item("ebook", .ebook)
    try seed.item("both", ebookFormat: "epub")
    let second = try await seed.library("second")
    try seed.item("twin", .ebook)
    try seed.item("twin", in: second)
    let reader = SpotlightLibraryReader(database: seed.database, digester: Probe())
    func rows(_ kind: SpotlightLibraryEntry.Kind) async throws -> [String] {
      try await reader.entries(accountID: seed.accountId, personalOnly: true, kinds: [kind]).map(\.itemID)
    }
    #expect(try await rows(.ebook) == ["ebook"])
    #expect(try await rows(.book) == ["both"])
    func playable(_ item: String) async throws -> SpotlightLibraryEntry? {
      try await reader.playable(accountID: seed.accountId, itemID: item, episodeID: nil)
    }
    #expect(try await playable("ebook") == nil)
    #expect(try await playable("twin") == nil)
    #expect(try await playable("both")?.kind == .book)

    var stream = reader.changes(accountID: seed.accountId).makeAsyncIterator()
    #expect(await stream.next() == [.full])
    try seed.item("ebook", .ebook, numAudioFiles: 1)
    #expect(await stream.next() == [.catalogue("lib1")])
    #expect(try await rows(.ebook).isEmpty)
    #expect(try await playable("ebook")?.kind == .book)
  }

  @Test func personalEpisodesAlsoIncludeOldDownloadsAndProgress() async throws {
    let seed = try await ReadingSeed.make()
    let show = try seed.item("show", .podcast)
    for index in 1...23 {
      let id = try await seed.episode(
        of: show, "ep-\(index)", title: "Episode", publishedAt: Date(timeIntervalSince1970: Double(index)))
      if index == 1 { try await seed.download(show, episode: id, state: .completed) }
      if index == 2 { try await seed.progress(show, episode: id, currentTime: 21, isFinished: false) }
    }
    let reader = SpotlightLibraryReader(database: seed.database, digester: Probe())
    let rows = try await reader.entries(accountID: seed.accountId, personalOnly: true)
    #expect(rows.filter { $0.kind == .episode }.count == 22)
    #expect(rows.filter(\.downloaded).first?.episodeID == "ep-1")
    #expect(rows.filter(\.continueEpisode).first?.episodeID == "ep-2")
    #expect(rows.contains { $0.episodeID == "ep-3" } == false)
    #expect(try await reader.entries(accountID: seed.accountId, itemID: "show").count == 24)
  }

  @Test func snapshotReplacementSignalsAndRetainsPerLibraryIdentity() async throws {
    let seed = try await ReadingSeed.make()
    let reader = SpotlightLibraryReader(database: seed.database, digester: Probe())
    var updates = reader.changes(accountID: seed.accountId).makeAsyncIterator()
    _ = await updates.next()
    try await AuthorSeriesEntityStore(database: seed.database).replaceSnapshot(
      accountID: seed.accountId, libraryID: "lib1",
      entries: [.init(kind: .author, entityID: "a", name: "Name", bookCount: 3)])
    #expect(await updates.next() == [.catalogue("lib1")])
    let rows = try await reader.entries(accountID: seed.accountId, personalOnly: true)
    #expect(rows == [.init(kind: .author, title: "Name", itemID: "a", libraryID: "lib1", bookCount: 3)])
  }

  private struct Disabled: NativePodcastSubscriptionsReading {
    func isEnabled() async -> Bool { false }
    func observeEnabled() -> AsyncStream<Bool> {
      AsyncStream {
        $0.yield(false)
        $0.finish()
      }
    }
  }

  @Test func rssUsesFingerprintAndPrimaryIdentityOnly() async throws {
    let seed = try await ReadingSeed.make()
    try seed.item("abs")
    let url = "https://example.org/show"
    let feed = try await RSSFeedStore(database: seed.database).subscribe(
      feedURL: #require(URL(string: url)), title: "Show", author: nil, synopsis: nil, artworkURL: nil,
      subscribedAt: Date())
    try await seed.database.writeAsync { db in
      var record = RSSEpisodeRecord(
        feedId: feed, identityKey: "primary", title: "Episode", enclosureURL: "https://example.org/a",
        lastSeenGeneration: 0)
      try record.insert(db)
    }
    let reader = SpotlightLibraryReader(database: seed.database, digester: Probe())
    let rows = try await reader.entries(accountID: nil, personalOnly: true)
    #expect(rows.count == 2)
    #expect(rows.allSatisfy { $0.feedFingerprint == PodcastFeedIdentity.fingerprint(url) })
    #expect(rows.first { $0.kind == .episode }?.episodeDigest == "match")
    let missing = try await reader.entries(accountID: nil, personalOnly: false, feedFingerprints: ["missing"])
    #expect(missing.isEmpty)
    #expect(try await reader.entries(accountID: nil, itemID: "rss:\(feed)").count == 2)
    let disabled = SpotlightLibraryReader(database: seed.database, digester: Probe(), native: Disabled())
    #expect(try await disabled.entries(accountID: seed.accountId, personalOnly: true).map(\.itemID) == ["abs"])
    #expect(try await disabled.entries(accountID: nil, itemID: "rss:\(feed)").isEmpty)
    #expect(try await disabled.matching(accountID: nil, kind: .episode, query: "Episode").isEmpty)
  }
}
