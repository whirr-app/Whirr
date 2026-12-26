import Foundation
import GRDB
import TestSupport
import Testing

@testable import Persistence

/// The storage ceiling never offers the newest next-in-series claim's book while it is
/// unfinished. Claims are one-shot, so an evicted successor would never return.
@Suite struct StorageEvictionSeriesClaimTests {

  @Test func theNewestUnfinishedClaimIsNotACandidateAndAnOlderOneIs() async throws {
    let world = try await World.make()
    let older = try await world.completedBook("older")
    let newest = try await world.completedBook("newest")
    try await world.claim("older", at: 1)
    try await world.claim("newest", at: 2)

    let candidates = try await world.store.fetchCandidates()

    #expect(candidates.map(\.itemId) == [older])
    #expect(candidates.contains { $0.itemId == newest } == false)
  }

  @Test func aFinishedNewestClaimIsStillACandidate() async throws {
    let world = try await World.make()
    let book = try await world.completedBook("book")
    try await world.claim("book", at: 1)
    try await world.finish(book)

    let candidates = try await world.store.fetchCandidates()

    #expect(candidates.map(\.itemId) == [book])
  }

  @Test func anUnclaimedBookIsACandidate() async throws {
    let world = try await World.make()
    let claimed = try await world.completedBook("claimed")
    let other = try await world.completedBook("other")
    try await world.claim("claimed", at: 1)

    let candidates = try await world.store.fetchCandidates()

    #expect(candidates.map(\.itemId) == [other])
    #expect(candidates.contains { $0.itemId == claimed } == false)
  }

  @Test func theClaimStopsProtectingOnceANewerClaimExists() async throws {
    let world = try await World.make()
    let first = try await world.completedBook("first")
    _ = try await world.completedBook("second")
    try await world.claim("first", at: 1)

    try await world.claim("second", at: 2)

    #expect(try await world.store.fetchCandidates().map(\.itemId) == [first])
  }

  @Test func theAtomicClaimReReadsTheSameProtection() async throws {
    let world = try await World.make()
    _ = try await world.completedBook("protected")
    let other = try await world.completedBook("other")
    try await world.claim("other", at: 1)
    try await world.claim("protected", at: 2)

    let claimed = try await world.store.claimUnion(targetBytes: 1)

    #expect(claimed.map(\.identity.itemId) == [other])
  }

  @Test func anotherAccountsClaimProtectsNothing() async throws {
    let world = try await World.make()
    let book = try await world.completedBook("book")
    try await world.database.writeAsync { db in
      var other = AccountRecord(
        clientUUID: UUID().uuidString, serverBaseURL: "https://other.example.com",
        serverUserId: "user-2", serverVersion: "2.35.1")
      try other.insert(db)
      try db.execute(
        sql: """
          INSERT INTO seriesSuccessorDownloadClaim
            (accountId, serverItemId, baseServerItemId, claimedAt) VALUES (?, 'book', 'x', ?)
          """,
        arguments: [other.id, Date(timeIntervalSince1970: 1)])
    }

    #expect(try await world.store.fetchCandidates().map(\.itemId) == [book])
  }

  /// A removal by hand records a claim too, to say no to the series. Downloading the book again must
  /// not put it beyond the storage limit.
  @Test func booksRemovedByHandAndDownloadedAgainAreCandidates() async throws {
    let world = try await World.make()
    let first = try await world.completedBook("first")
    let second = try await world.completedBook("second")
    try await world.downloads.declineAutomaticDownloads(of: world.downloads.fetchAll(), at: Date())

    #expect(try await world.store.fetchCandidates().map(\.itemId) == [first, second])
  }

  // MARK: - World

  private struct World {
    let database: AppDatabase
    let accountId: Int64
    let libraryId: Int64
    let downloads: DownloadStore
    let store: StorageEvictionStore

    static func make() async throws -> World {
      let database = try AppDatabase.inMemory()
      let (accountId, libraryId) = try await HomeReadingFixtures.seedAccountAndLibrary(
        database, serverLibraryId: "lib1")
      return World(
        database: database, accountId: accountId, libraryId: libraryId,
        downloads: try DownloadStore(database: database),
        store: StorageEvictionStore(database: database, accountId: accountId))
    }

    /// An audiobook with a completed download, returning its row id.
    func completedBook(_ serverItemId: String) async throws -> Int64 {
      let itemId = try await database.writeAsync { [accountId, libraryId] db -> Int64 in
        var item = HomeReadingFixtures.audiobook(
          accountId: accountId, libraryId: libraryId, serverItemId: serverItemId)
        try item.insert(db)
        return try #require(item.id)
      }
      try HomeReadingFixtures.completeDownload(downloads, accountId: accountId, itemId: itemId)
      return itemId
    }

    func claim(_ serverItemId: String, at seconds: TimeInterval) async throws {
      try await database.writeAsync { [accountId] db in
        try db.execute(
          sql: """
            INSERT INTO seriesSuccessorDownloadClaim
              (accountId, serverItemId, baseServerItemId, claimedAt) VALUES (?, ?, 'base', ?)
            """,
          arguments: [accountId, serverItemId, Date(timeIntervalSince1970: seconds)])
      }
    }

    func finish(_ itemId: Int64) async throws {
      try await HomeReadingFixtures.writeProgress(
        database, accountId: accountId, itemId: itemId, currentTime: 100, isFinished: true,
        localSequence: 1)
    }
  }
}
