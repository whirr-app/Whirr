import Foundation
import GRDB
import TestSupport
import Testing

@testable import Persistence

/// The base book (pick the most recently active unfinished audiobook, then test it against a
/// quarter of its duration) and the one-shot claims behind the next-in-series download.
@Suite struct SeriesSuccessorDownloadStoreTests {

  // MARK: - Base selection

  @Test func noProgressMeansNoBase() async throws {
    let world = try await World.make()

    #expect(try await world.store.currentBase() == nil)
  }

  @Test func aBookExactlyAQuarterThroughIsTheBase() async throws {
    let world = try await World.make()
    try await world.listen("a", duration: 1_000, at: 250, recency: 1)

    #expect(try await world.store.currentBase() == "a")
  }

  @Test func aBookJustUnderAQuarterThroughIsNotTheBase() async throws {
    let world = try await World.make()
    try await world.listen("a", duration: 1_000, at: 249, recency: 1)

    #expect(try await world.store.currentBase() == nil)
  }

  @Test func theMostRecentBookWinsEvenBelowAQuarterAndAnOlderOneDoesNotStandIn() async throws {
    let world = try await World.make()
    try await world.listen("older", duration: 1_000, at: 600, recency: 1)
    try await world.listen("newer", duration: 1_000, at: 100, recency: 2)

    #expect(try await world.store.currentBase() == nil)
  }

  @Test func theMostRecentBookIsTheBaseWhenItIsPastAQuarter() async throws {
    let world = try await World.make()
    try await world.listen("older", duration: 1_000, at: 600, recency: 1)
    try await world.listen("newer", duration: 1_000, at: 300, recency: 2)

    #expect(try await world.store.currentBase() == "newer")
  }

  @Test func aNilOrZeroDurationNeverQualifies() async throws {
    let world = try await World.make()
    try await world.listen("nil-duration", duration: nil, at: 900, recency: 1)
    #expect(try await world.store.currentBase() == nil)

    let zero = try await World.make()
    try await zero.listen("zero-duration", duration: 0, at: 900, recency: 1)
    #expect(try await zero.store.currentBase() == nil)
  }

  @Test func aBookHiddenFromContinueListeningIsSkippedForTheNextMostRecent() async throws {
    let world = try await World.make()
    try await world.listen("visible", duration: 1_000, at: 500, recency: 1)
    try await world.listen("hidden", duration: 1_000, at: 500, recency: 2, hidden: true)

    #expect(try await world.store.currentBase() == "visible")
  }

  @Test func anEbookOnlyRecentReadIsNotTheBase() async throws {
    let world = try await World.make()
    try await world.listen("audio", duration: 1_000, at: 500, recency: 1)
    try await world.listen("ebook", duration: 1_000, at: 500, recency: 2, audioFiles: 0)

    #expect(try await world.store.currentBase() == "audio")
  }

  @Test func aBookWithNoAudioFileCountIsNotTheBase() async throws {
    let world = try await World.make()
    try await world.listen("unsynced", duration: 1_000, at: 500, recency: 1, audioFiles: nil)

    #expect(try await world.store.currentBase() == nil)
  }

  @Test func aFinishedBookIsNotTheBase() async throws {
    let world = try await World.make()
    try await world.listen("done", duration: 1_000, at: 900, recency: 1, finished: true)

    #expect(try await world.store.currentBase() == nil)
  }

  @Test func aPodcastIsNotTheBase() async throws {
    let world = try await World.make()
    try await world.listen("show", duration: 1_000, at: 900, recency: 1, mediaKind: "podcast")

    #expect(try await world.store.currentBase() == nil)
  }

  @Test func aBookInAnExcludedLibraryIsNotTheBase() async throws {
    let world = try await World.make()
    try await world.listen("a", duration: 1_000, at: 500, recency: 1)
    try await world.database.writeAsync { db in
      try db.execute(sql: "UPDATE library SET isIncluded = 0")
    }

    #expect(try await world.store.currentBase() == nil)
  }

  @Test func equalRecencyBreaksTiesByServerItemId() async throws {
    let world = try await World.make()
    try await world.listen("b", duration: 1_000, at: 500, recency: 1)
    try await world.listen("a", duration: 1_000, at: 100, recency: 1)

    // "a" sorts first but is below a quarter: pick-then-test, so no base.
    #expect(try await world.store.currentBase() == nil)
  }

  // MARK: - Observation

  @Test func observeBaseEmitsTheBaseAndSuppressesProgressWritesThatDoNotChangeIt() async throws {
    let world = try await World.make()
    try await world.listen("a", duration: 1_000, at: 300, recency: 1)
    let observed = PersistenceObservationCollector(world.store.observeBase())
    #expect(await TestSupport.waitUntil { observed.values == ["a"] })

    // Progress ticks inside the same book re-run the observation but not the consumer.
    try await world.listen("a", duration: 1_000, at: 400, recency: 2)
    try await world.listen("a", duration: 1_000, at: 500, recency: 3)
    // A newer book below a quarter takes the base away.
    try await world.listen("b", duration: 1_000, at: 10, recency: 4)

    #expect(await TestSupport.waitUntil { observed.values.last == .some(nil) })
    #expect(observed.values == ["a", nil])
  }

  // MARK: - Claims

  @Test func aClaimRoundTrips() async throws {
    let world = try await World.make()

    #expect(try await world.store.hasClaim(serverItemId: "b") == false)
    try await world.store.recordClaim(serverItemId: "b", base: "a", at: Date(timeIntervalSince1970: 5))

    #expect(try await world.store.hasClaim(serverItemId: "b"))
    #expect(try await world.store.hasClaim(serverItemId: "c") == false)
    let bases = try await world.claimedBases()
    #expect(bases == ["a"])
  }

  @Test func recordingAClaimTwiceKeepsTheFirst() async throws {
    let world = try await World.make()

    try await world.store.recordClaim(serverItemId: "b", base: "a", at: Date(timeIntervalSince1970: 5))
    try await world.store.recordClaim(serverItemId: "b", base: "z", at: Date(timeIntervalSince1970: 9))

    #expect(try await world.claimedBases() == ["a"])
  }

  @Test func claimsDoNotSurviveAccountRemoval() async throws {
    let world = try await World.make()
    try await world.store.recordClaim(serverItemId: "b", base: "a", at: Date())

    try await world.database.writeAsync { db in
      try db.execute(sql: "DELETE FROM account WHERE id = ?", arguments: [world.accountId])
    }

    let count = try await world.database.readAsync { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM seriesSuccessorDownloadClaim")
    }
    #expect(count == 0)
  }

  // MARK: - World

  private struct World {
    let database: AppDatabase
    let store: SeriesSuccessorDownloadStore
    let accountId: Int64
    let libraryId: Int64

    static func make() async throws -> World {
      let database = try AppDatabase.inMemory()
      let (accountId, libraryId) = try await HomeReadingFixtures.seedAccountAndLibrary(
        database, serverLibraryId: "lib1")
      return World(
        database: database, store: SeriesSuccessorDownloadStore(database: database),
        accountId: accountId, libraryId: libraryId)
    }

    func claimedBases() async throws -> [String] {
      try await database.readAsync { db in
        try String.fetchAll(db, sql: "SELECT baseServerItemId FROM seriesSuccessorDownloadClaim")
      }
    }

    /// Creates the book if needed, then writes its progress. `recency` stands in for when the
    /// listener last played it.
    func listen(
      _ serverItemId: String, duration: Double?, at currentTime: Double, recency: Int64,
      finished: Bool = false, hidden: Bool = false, audioFiles: Int? = 3,
      mediaKind: String = "book"
    ) async throws {
      let itemId = try await database.writeAsync { [accountId, libraryId] db -> Int64 in
        if let existing = try ItemRecord
          .filter(Column("accountId") == accountId && Column("serverItemId") == serverItemId)
          .fetchOne(db)?.id
        {
          return existing
        }
        var item = HomeReadingFixtures.audiobook(
          accountId: accountId, libraryId: libraryId, serverItemId: serverItemId)
        item.mediaKind = mediaKind
        item.durationSeconds = duration
        item.numAudioFiles = audioFiles
        try item.insert(db)
        return try #require(item.id)
      }
      try await HomeReadingFixtures.writeProgress(
        database, accountId: accountId, itemId: itemId, currentTime: currentTime,
        isFinished: finished, localSequence: recency)
      if hidden {
        try await database.writeAsync { db in
          try db.execute(
            sql: "UPDATE mediaProgress SET hideFromContinueListening = 1 WHERE itemId = ?",
            arguments: [itemId])
        }
      }
    }
  }
}
