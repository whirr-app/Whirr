import Foundation
import Persistence
import Testing

@testable import AppModel

@Suite struct LibraryDiscoveryTests {
  @Test func rejectsEmbeddedFeedAddresses() {
    let row = SpotlightLibraryEntry(
      kind: .book, title: "Audio", itemID: "book", libraryID: "library",
      author: "Name https://example.org/feed?key=secret")
    #expect(LibraryEntityID(row) == nil)
  }

  @Test func codec() throws {
    for key in [
      LibraryEntityID.book("a/b:%"), .ebook("a/b:%"), .show("a"), .episode("x", "e:1"),
      .author("library", "a"), .series("library", "s"),
      .rssShow(String(repeating: "a", count: 64)),
      .rssEpisode(String(repeating: "b", count: 64), String(repeating: "1", count: 64)),
    ] {
      #expect(LibraryEntityID(rawValue: key.rawValue) == key)
    }
    for value in [
      "", "book:", "book:a/b", "ebook:", "ebook:a/b", "episode:abs:a", "show:rss:1", "episode:rss:a/https://host",
      "author:a/b/c", "book:a%2fb", "book:https%3A%2F%2Fsecret",
    ] {
      #expect(LibraryEntityID(rawValue: value) == nil)
    }
    #expect(LibraryEntityID.domain(binding: "account", library: "x.y").filter { $0 == "." }.count == 1)
    let bucket = LibraryEntityID.catalogueDomain(binding: "account", library: "x.y", entity: "book:a")
    #expect(bucket.hasPrefix(LibraryEntityID.domain(binding: "account", library: "x.y") + "-b"))
    #expect(bucket.filter { $0 == "." }.count == 1)
  }
}

extension LibraryDiscoveryTests {
  @Test func playShowOnlySelectsAnUnfinishedEpisode() {
    let show = SpotlightLibraryEntry(kind: .show, title: "Show", itemID: "s")
    let active = SpotlightLibraryEntry(
      kind: .episode, title: "Part 1", itemID: "s", episodeID: "e1", inProgress: true, continueEpisode: true)
    let newer = SpotlightLibraryEntry(
      kind: .episode, title: "Part 2", itemID: "s", episodeID: "e2", publishedAt: Date())
    let done = SpotlightLibraryEntry(
      kind: .episode, title: "Part 3", itemID: "s", episodeID: "e3", publishedAt: .distantFuture, finished: true)
    #expect(LibraryEntityResolver.pickEpisode([show, done]) == nil)
    #expect(LibraryEntityResolver.pickEpisode([active, newer, done]) == active)
    #expect(LibraryEntityResolver.pickEpisode([newer, done]) == newer)
  }

  @MainActor @Test func interruptedDomainIsNeverConsideredCurrent() async throws {
    let db = try AppDatabase.inMemory()
    let store = SpotlightDomainStore(database: db, account: nil)
    let sut = LibraryIndexCoordinator(binding: "device", store: store)
    let writer = ProbeWriter()
    // One show's episodes share a domain, so the replacement spans two pages of one domain.
    let original = [SpotlightLibraryEntry(kind: .episode, title: "A", itemID: "s", libraryID: "L", episodeID: "a")]
    try await sut.reconcile(original, writer: writer)
    try await sut.reconcile(original, writer: writer)
    #expect(writer.pages == [1])
    let replacement = (0..<201).map {
      SpotlightLibraryEntry(kind: .episode, title: "B", itemID: "s", libraryID: "L", episodeID: String($0))
    }
    writer.failPage = 3
    do {
      try await sut.reconcile(replacement, writer: writer)
      Issue.record("expected a write failure")
    } catch ProbeWriter.Failure.interrupted {}
    #expect(try await store.digests().values.first == "")
    try await sut.reconcile(original, writer: writer)
    #expect(writer.pages == [1, 200, 1, 1])
    writer.state = nil
    try await sut.reconcile(original, writer: writer)
    #expect(writer.pages.count == 4)
    try await sut.reconcile(original, writer: writer, verify: true)
    #expect(writer.pages.count == 5)
    try await sut.reconcile([], writer: writer)
    #expect(try await store.digests().isEmpty)
    #expect(writer.deletions == 5)
  }

  @MainActor @Test func repairsOnlyRequestedEntriesWhenDigestsAreCurrent() async throws {
    let db = try AppDatabase.inMemory()
    let sut = LibraryIndexCoordinator(binding: "device", store: SpotlightDomainStore(database: db, account: nil))
    let writer = ProbeWriter()
    let books = ["a", "b"].map {
      SpotlightLibraryEntry(kind: .episode, title: $0, itemID: "s", libraryID: "L", episodeID: $0)
    }
    try await sut.reconcile(books, writer: writer)
    try await sut.reconcile(books, writer: writer, requested: ["episode:abs:s/a", "episode:abs:s/missing"])
    #expect(writer.pages == [2, 1])
    #expect(writer.deletions == 1)
    try await sut.reconcile(books, writer: writer, rebuild: .book)
    #expect(writer.pages == [2, 1])
    try await sut.reconcile(books, writer: writer, rebuild: .episode)
    #expect(writer.pages == [2, 1, 2])
    #expect(writer.deletions == 2)
  }

  /// A refill with nothing to change makes no index call at all, and a new episode rewrites only
  /// its own show's domain.
  @MainActor @Test func unchangedLibraryMakesNoIndexCallsAndShowsAreSeparateDomains() async throws {
    let db = try AppDatabase.inMemory()
    let store = SpotlightDomainStore(database: db, account: nil)
    let sut = LibraryIndexCoordinator(binding: "device", store: store)
    let writer = ProbeWriter()
    func episodes(_ show: String, _ count: Int) -> [SpotlightLibraryEntry] {
      (0..<count).map {
        SpotlightLibraryEntry(kind: .episode, title: "E", itemID: show, libraryID: "L", episodeID: "\(show)-\($0)")
      }
    }
    let native = (0..<3).map {
      SpotlightLibraryEntry(
        kind: .episode, title: "N", itemID: "rss:1", episodeID: "n\($0)",
        feedFingerprint: String(repeating: "f", count: 64), episodeDigest: String(repeating: "\($0)", count: 64))
    }
    let library = episodes("a", 2) + episodes("b", 3) + native
    let ids = try await sut.reconcile(library, writer: writer, verify: true)
    #expect(ids.count == 8)
    #expect(Set(writer.domains).count == 3)
    #expect(writer.domains.allSatisfy { $0.hasPrefix("device.episodes-") && $0.count == 80 })
    #expect(Set(try await store.digests().keys).count == 3)

    let calls = writer.calls
    for _ in 0..<3 { try await sut.reconcile(library, writer: writer) }
    #expect(writer.calls == calls)

    writer.domains = []
    try await sut.reconcile(library + episodes("a", 3).suffix(1), writer: writer)
    #expect(writer.domains == [LibraryEntityID.personalDomain(binding: "device", show: "abs:a")])
    #expect(writer.pages.last == 3)
  }

  @MainActor @Test func indexLossIsDetectedWithoutReadingTheLibrary() async throws {
    let db = try AppDatabase.inMemory()
    let store = SpotlightDomainStore(database: db, account: nil)
    let sut = LibraryIndexCoordinator(binding: "device", store: store)
    let writer = ProbeWriter()
    #expect(try await sut.indexLost(writer: writer) == false)
    try await sut.reconcile(
      [SpotlightLibraryEntry(kind: .book, title: "A", itemID: "a", libraryID: "L")], writer: writer)
    #expect(try await sut.indexLost(writer: writer) == false)
    writer.state = Data("other".utf8)
    #expect(try await sut.indexLost(writer: writer))
    #expect(try await store.digests().values.allSatisfy(\.isEmpty))
  }

  @MainActor @Test func partialPassDeletesOnlyOwnedDomainsAndDetectsLoss() async throws {
    let store = SpotlightDomainStore(database: try AppDatabase.inMemory(), account: nil)
    let sut = LibraryIndexCoordinator(binding: "device", store: store)
    let writer = ProbeWriter()
    let a = SpotlightLibraryEntry(kind: .book, title: "A", itemID: "a", libraryID: "L")
    let b = SpotlightLibraryEntry(kind: .book, title: "B", itemID: "b", libraryID: "M")
    let episode = SpotlightLibraryEntry(kind: .episode, title: "E", itemID: "s", libraryID: "P", episodeID: "e")
    try await sut.reconcile([a, b, episode], writer: writer)
    try await sut.reconcile([], writer: writer, changes: [.catalogue("L")])
    #expect(try await store.digests().count == 2)
    try await sut.reconcile([], writer: writer, changes: [.personal])
    #expect(
      try await store.digests().keys.sorted() == [
        LibraryEntityID.catalogueDomain(binding: "device", library: "M", entity: LibraryEntityID.book("b").rawValue)
      ])
    writer.state = nil
    await #expect(throws: LibraryIndexCoordinator.IndexLost.self) {
      try await sut.reconcile([a], writer: writer, changes: [.catalogue("L")])
    }
    try await sut.reconcile([a, b], writer: writer)
    #expect(try await store.digests().count == 2)
  }

  /// A library's books and people are spread over 64 domains, so one changed book rewrites a
  /// sixty-fourth of the library rather than all of it.
  @MainActor @Test func oneChangedBookRewritesOnlyItsBucket() async throws {
    let store = SpotlightDomainStore(database: try AppDatabase.inMemory(), account: nil)
    let sut = LibraryIndexCoordinator(binding: "device", store: store)
    let writer = ProbeWriter()
    let books = (0..<400).map {
      SpotlightLibraryEntry(kind: .book, title: "Book \($0)", itemID: "b\($0)", libraryID: "L")
    }
    try await sut.reconcile(books, writer: writer)
    let library = LibraryEntityID.domain(binding: "device", library: "L")
    #expect((56...64).contains(Set(writer.domains).count))
    #expect(writer.domains.allSatisfy { $0.hasPrefix(library + "-b") })

    writer.domains = []
    var changed = books
    changed[7] = SpotlightLibraryEntry(kind: .book, title: "Renamed", itemID: "b7", libraryID: "L")
    try await sut.reconcile(changed, writer: writer)
    let own = LibraryEntityID.catalogueDomain(
      binding: "device", library: "L", entity: LibraryEntityID.book("b7").rawValue)
    #expect(writer.domains == [own])
    #expect(writer.pages.last.map { $0 < 20 } == true)

    try await sut.reconcile([], writer: writer, changes: [.catalogue("L")])
    #expect(try await store.digests().isEmpty)
  }

  /// The first fill usually runs before covers are cached. A later full pass repairs only the
  /// domains that gained one, and a cover that never arrives costs no rewrite.
  @MainActor @Test func coversArrivingLaterRewriteOnlyTheirDomain() async throws {
    let store = SpotlightDomainStore(database: try AppDatabase.inMemory(), account: nil)
    let sut = LibraryIndexCoordinator(binding: "device", store: store)
    let writer = ProbeWriter()
    let books = (0..<40).map {
      SpotlightLibraryEntry(kind: .book, title: "Book \($0)", itemID: "b\($0)", libraryID: "L")
    }
    writer.uncovered = ["b7", "b9"]
    try await sut.reconcile(books, writer: writer)
    let calls = writer.calls
    try await sut.reconcile(books, writer: writer)
    #expect(writer.calls == calls)

    writer.domains = []
    writer.uncovered = ["b9"]
    try await sut.reconcile(books, writer: writer, changes: [.catalogue("L")])
    #expect(writer.domains.isEmpty)
    try await sut.reconcile(books, writer: writer)
    #expect(
      writer.domains == [
        LibraryEntityID.catalogueDomain(
          binding: "device", library: "L", entity: LibraryEntityID.book("b7").rawValue)
      ])
    try await sut.reconcile(books, writer: writer)
    #expect(writer.domains.count == 1)
  }

  @MainActor @Test func aReplacedCoverRewritesItsBook() async throws {
    let store = SpotlightDomainStore(database: try AppDatabase.inMemory(), account: nil)
    let sut = LibraryIndexCoordinator(binding: "device", store: store)
    let writer = ProbeWriter()
    func book(_ revision: Double) -> SpotlightLibraryEntry {
      SpotlightLibraryEntry(
        kind: .book, title: "A", itemID: "a", libraryID: "L",
        serverUpdatedAt: Date(timeIntervalSince1970: revision))
    }
    try await sut.reconcile([book(1)], writer: writer)
    try await sut.reconcile([book(2)], writer: writer)
    #expect(writer.pages == [1, 1])
  }

  @Test func aSeriesBorrowsItsFirstBooksCoverFromItsOwnLibrary() {
    let revision = Date(timeIntervalSince1970: 5)
    func book(_ id: String, _ series: String?, library: String = "L") -> SpotlightLibraryEntry {
      SpotlightLibraryEntry(
        kind: .book, title: id, itemID: id, libraryID: library, series: series, serverUpdatedAt: revision)
    }
    let series = SpotlightLibraryEntry(kind: .series, title: "Ringworld", itemID: "s", libraryID: "L")
    let empty = SpotlightLibraryEntry(kind: .series, title: "Other", itemID: "o", libraryID: "L")
    let author = SpotlightLibraryEntry(kind: .author, title: "Ringworld", itemID: "p", libraryID: "L")
    let rows = LibraryIndexCoordinator.lendingCovers([
      series, empty, author, book("bonus", "Ringworld"), book("two", "Ringworld #2"),
      book("one", "ringworld #1"), book("zero", "Ringworld #0", library: "M"),
    ])
    #expect(rows[0].artworkItemID == "one")
    #expect(rows[0].serverUpdatedAt == revision)
    #expect(rows[1] == empty)
    #expect(rows[2] == author)
  }

  @Test func aSeriesOfEbooksBorrowsACoverToo() {
    let series = SpotlightLibraryEntry(kind: .series, title: "Saga", itemID: "s", libraryID: "L")
    let ebook = SpotlightLibraryEntry(kind: .ebook, title: "One", itemID: "one", libraryID: "L", series: "Saga #1")
    #expect(LibraryIndexCoordinator.lendingCovers([series, ebook]).first?.artworkItemID == "one")
  }

  /// A saved book shortcut must not start naming an ebook, nor an ebook's id reach a player.
  @Test func anEbookResolvesAndIsSuggestedOnlyAsAnEbook() async throws {
    let database = try AppDatabase.inMemory()
    let account = try await database.writeAsync { db -> Int64 in
      var account = AccountRecord(
        clientUUID: "account", serverBaseURL: "https://example.org", serverUserId: "u", serverVersion: "2")
      try account.insert(db)
      var library = LibraryRecord(accountId: account.id!, serverLibraryId: "L", mediaType: "book", name: "Books")
      try library.insert(db)
      var item = ItemRecord(
        accountId: account.id!, libraryId: library.id!, serverItemId: "e", mediaKind: "book", title: "Black Wave",
        sortTitle: "Black Wave", numAudioFiles: 0, ebookFormat: "epub")
      try item.insert(db)
      return account.id!
    }
    let resolver = LibraryEntityResolver(
      reader: SpotlightLibraryReader(database: database, digester: NoDigest()), accountID: account)
    #expect(try await resolver.resolve(["ebook:e"]).map(\.title) == ["Black Wave"])
    #expect(try await resolver.resolve(["book:e"]).isEmpty)
    #expect(try await resolver.suggestions(kind: .ebook).map(\.itemID) == ["e"])
    #expect(try await resolver.suggestions(kind: .book).isEmpty)
  }

  private struct NoDigest: SpotlightEpisodeDigesting {
    func episodeDigest(identityKey: String) -> String { "" }
  }

  @MainActor private final class ProbeWriter: SearchIndexWriting {
    enum Failure: Error { case interrupted }
    var state: Data?
    var pages: [Int] = []
    var domains: [String] = []
    var failPage: Int?
    var deletions = 0
    var stateReads = 0
    var uncovered = Set<String>()
    var calls: Int { stateReads + deletions + pages.count }
    func clientState() async throws -> Data? {
      stateReads += 1
      return state
    }
    func delete(domain: String) async throws { deletions += 1 }
    func write(_ entries: [SpotlightLibraryEntry], domain: String, expected: Data?, state: Data) async throws
      -> Int
    {
      #expect(self.state == expected)
      pages.append(entries.count)
      domains.append(domain)
      if failPage == pages.count { throw Failure.interrupted }
      self.state = state
      return try await missingCovers(entries)
    }
    func missingCovers(_ entries: [SpotlightLibraryEntry]) async throws -> Int {
      entries.count { uncovered.contains($0.itemID) }
    }
  }
}
