import Foundation
import GRDB
import TestSupport
import Testing

@testable import Persistence

@Suite struct ListeningTraceStoreTests {

  private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

  private static func sample(
    _ item: String = "book-1", at seconds: TimeInterval, position: Double, run: Int64 = 1,
    closing: ListeningTraceClosing? = nil
  ) -> ListeningTraceSample {
    ListeningTraceSample(
      itemID: item, recordedAt: t0.addingTimeInterval(seconds), position: position, runId: run,
      closing: closing)
  }

  @Test func appendedSamplesReadBackInClockOrderWithinTheRange() async throws {
    let fixture = try await Fixture()
    try await fixture.store.append([
      Self.sample(at: 30, position: 130),
      Self.sample(at: 0, position: 100),
      Self.sample(at: 15, position: 115, closing: .break),
      Self.sample(at: 15, position: 115, run: 2),
      Self.sample(at: 45, position: 145, run: 2, closing: .stop),
    ])

    let all = try await fixture.store.samples(
      itemID: "book-1", from: Self.t0, to: Self.t0.addingTimeInterval(60))
    #expect(all.map(\.position) == [100, 115, 115, 130, 145])
    #expect(all.map(\.runId) == [1, 1, 2, 1, 2])
    #expect(all[1].closing == .break)
    #expect(all[4].closing == .stop)

    let middle = try await fixture.store.samples(
      itemID: "book-1", from: Self.t0.addingTimeInterval(10), to: Self.t0.addingTimeInterval(30))
    #expect(middle.map(\.position) == [115, 115, 130])
  }

  @Test func samplesAreScopedToTheItem() async throws {
    let fixture = try await Fixture()
    try await fixture.store.append([
      Self.sample("book-1", at: 0, position: 1),
      Self.sample("book-2", at: 0, position: 2),
    ])

    let book2 = try await fixture.store.samples(
      itemID: "book-2", from: Self.t0, to: Self.t0.addingTimeInterval(1))
    #expect(book2.map(\.position) == [2])
  }

  @Test func aSampleForAnItemNotInTheLibraryIsDropped() async throws {
    let fixture = try await Fixture()
    try await fixture.store.append([Self.sample("missing", at: 0, position: 1)])

    #expect(try await fixture.rowCount() == 0)
  }

  @Test func latestSampleIsTheMostRecentForTheItem() async throws {
    let fixture = try await Fixture()
    #expect(try await fixture.store.latestSample(itemID: "book-1") == nil)
    try await fixture.store.append([
      Self.sample(at: 0, position: 100),
      Self.sample(at: 30, position: 130, closing: .stop),
      Self.sample("book-2", at: 60, position: 5),
    ])

    #expect(try await fixture.store.latestSample(itemID: "book-1")?.position == 130)
  }

  @Test func pruneDeletesOnlyOlderSamples() async throws {
    let fixture = try await Fixture()
    try await fixture.store.append([
      Self.sample(at: 0, position: 100),
      Self.sample(at: 100, position: 200),
    ])

    try await fixture.store.prune(olderThan: Self.t0.addingTimeInterval(50))

    let remaining = try await fixture.store.samples(
      itemID: "book-1", from: .distantPast, to: .distantFuture)
    #expect(remaining.map(\.position) == [200])
  }

  @Test func clearDeletesEverySample() async throws {
    let fixture = try await Fixture()
    try await fixture.store.append([
      Self.sample("book-1", at: 0, position: 1),
      Self.sample("book-2", at: 0, position: 2),
    ])

    try await fixture.store.clear()

    #expect(try await fixture.rowCount() == 0)
  }

  @Test func samplesCascadeWithTheirItem() async throws {
    let fixture = try await Fixture()
    try await fixture.store.append([
      Self.sample("book-1", at: 0, position: 1),
      Self.sample("book-2", at: 0, position: 2),
    ])

    try await fixture.database.writeAsync { db in
      try db.execute(sql: "DELETE FROM item WHERE serverItemId = 'book-1'")
    }

    #expect(try await fixture.rowCount() == 1)
  }

  @Test func samplesCascadeWithTheirAccount() async throws {
    let fixture = try await Fixture()
    try await fixture.store.append([Self.sample(at: 0, position: 1)])

    try AccountRemover(database: fixture.database).removeAccount(accountId: fixture.accountId)

    #expect(try await fixture.rowCount() == 0)
  }

  @Test func samplesSurviveALibraryRefreshUpsertOfTheirItem() async throws {
    let fixture = try await Fixture()
    try await fixture.store.append([Self.sample(at: 0, position: 1)])

    let refreshed = PersistenceFixtures.item(
      accountId: fixture.accountId, libraryId: fixture.libraryId, serverItemId: "book-1",
      title: "Renamed", sortTitle: "renamed")
    try ItemDAO(database: fixture.database).upsert(refreshed)

    let samples = try await fixture.store.samples(
      itemID: "book-1", from: .distantPast, to: .distantFuture)
    #expect(samples.map(\.position) == [1])
  }

  @Test func aStoreForAnotherAccountSeesNothing() async throws {
    let fixture = try await Fixture()
    try await fixture.store.append([Self.sample(at: 0, position: 1)])

    let other = ListeningTraceStore(database: fixture.database, accountId: fixture.accountId + 1)
    #expect(
      try await other.samples(itemID: "book-1", from: .distantPast, to: .distantFuture).isEmpty)
    try await other.clear()
    #expect(try await fixture.rowCount() == 1)
  }

  // MARK: - Fixture

  private struct Fixture {
    let database: AppDatabase
    let accountId: Int64
    let libraryId: Int64
    let store: ListeningTraceStore

    init() async throws {
      let database = try AppDatabase.inMemory()
      let ids = try await database.writeAsync { db -> (Int64, Int64) in
        var account = PersistenceFixtures.account()
        try account.insert(db)
        var library = LibraryRecord(
          accountId: account.id!, serverLibraryId: "library-1", mediaType: "book", name: "Library")
        try library.insert(db)
        for id in ["book-1", "book-2"] {
          var item = PersistenceFixtures.item(
            accountId: account.id!, libraryId: library.id!, serverItemId: id)
          try item.insert(db)
        }
        return (account.id!, library.id!)
      }
      self.database = database
      accountId = ids.0
      libraryId = ids.1
      store = ListeningTraceStore(database: database, accountId: accountId)
    }

    func rowCount() async throws -> Int {
      try await database.readAsync { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM listeningTrace") ?? 0
      }
    }
  }
}
