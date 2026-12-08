import Foundation
import GRDB
import TestSupport
import Testing

@testable import Persistence

/// v112's `readingAnchorJSON`: written beside the reading position,
/// device-only, and cleared wherever the position is.
@Suite struct ReadingAnchorStoreTests {
  private static let serverItemID = "book-1"
  private static let origin = "device"
  private static let anchor = "{\"cssSelector\":\"#p12\"}"

  private struct Book {
    let database: AppDatabase
    let accountID: Int64
    let itemRowID: Int64
    let progress: MediaProgressDAO
    let intents: ItemProgressIntentStore

    init() async throws {
      database = try AppDatabase.inMemory()
      let database = database
      let (accountID, libraryID) = try await database.writeAsync { db in
        var account = AccountRecord(
          clientUUID: ReadingAnchorStoreTests.origin, serverBaseURL: "https://example.test",
          serverUserId: "user", serverVersion: "2.26.0")
        try account.insert(db)
        var library = LibraryRecord(
          accountId: account.id!, serverLibraryId: "lib", mediaType: "book", name: "Books")
        try library.insert(db)
        return (account.id!, library.id!)
      }
      self.accountID = accountID
      itemRowID = try await PersistenceFixtures.insertItem(
        database, accountId: accountID, libraryId: libraryID,
        serverItemId: ReadingAnchorStoreTests.serverItemID, durationSeconds: 36_000)
      progress = MediaProgressDAO(database: database)
      intents = try ItemProgressIntentStore(database: database)
    }

    var identity: MediaProgressIdentity { .item(itemId: itemRowID) }

    func stored() async throws -> MediaProgressRecord {
      try #require(await progress.fetchCurrentAsync(accountId: accountID, identity: identity))
    }

    func read(_ fraction: Double) async throws {
      _ = try await progress.writeEbookPositionAndEnqueueAsync(
        accountId: accountID, identity: identity, entityKey: ReadingAnchorStoreTests.serverItemID,
        readingPositionJSON: "{\"href\":\"chapter.xhtml\"}", ebookProgress: fraction,
        ebookLocation: nil, originKey: ReadingAnchorStoreTests.origin,
        now: Date(timeIntervalSince1970: 3_000))
    }

    func anchor() async throws {
      try await progress.writeReadingAnchorAsync(
        accountId: accountID, serverItemId: ReadingAnchorStoreTests.serverItemID,
        readingAnchorJSON: ReadingAnchorStoreTests.anchor)
    }
  }

  @Test func anAnchorIsStoredBesideThePosition() async throws {
    let book = try await Book()
    try await book.read(0.3)
    try await book.anchor()

    let stored = try await book.stored()
    #expect(stored.readingAnchorJSON == Self.anchor)
    #expect(stored.readingPositionJSON == "{\"href\":\"chapter.xhtml\"}")
  }

  @Test func anAnchorWithoutAProgressRowIsDropped() async throws {
    let book = try await Book()
    try await book.anchor()

    #expect(try await book.progress.fetchCurrentAsync(accountId: book.accountID, identity: book.identity) == nil)
  }

  @Test func anAnchorTooLargeIsRefused() async throws {
    let book = try await Book()
    try await book.read(0.3)
    await #expect(throws: (any Error).self) {
      try await book.progress.writeReadingAnchorAsync(
        accountId: book.accountID, serverItemId: Self.serverItemID,
        readingAnchorJSON: String(repeating: "a", count: 100_000))
    }
  }

  @Test func anEbookResetClearsTheAnchor() async throws {
    let book = try await Book()
    try await book.read(0.3)
    try await book.anchor()
    try book.intents.resetEbookProgress(itemID: Self.serverItemID, originKey: Self.origin)

    #expect(try await book.stored().readingAnchorJSON == nil)
  }

  @Test func anAppliedServerEbookChangeClearsTheAnchor() async throws {
    let book = try await Book()
    try await book.read(0.3)
    try await book.anchor()
    try await book.progress.applyServerCompositeResolutionAsync(
      accountId: book.accountID, identity: book.identity, currentTime: nil, isFinished: false,
      ebookProgress: 0.5, ebookLocation: nil, hideFromContinueListening: false,
      serverUpdatedAt: Date(timeIntervalSince1970: 4_000),
      resolution: .init(audioPosition: .keepLocal, ebookPosition: .applyServer, sharedFinish: .keepLocal))

    #expect(try await book.stored().readingAnchorJSON == nil)
  }

  @Test func anAppliedServerAudioChangeLeavesTheAnchor() async throws {
    let book = try await Book()
    try await book.read(0.3)
    try await book.anchor()
    try await book.progress.applyServerCompositeResolutionAsync(
      accountId: book.accountID, identity: book.identity, currentTime: 500, isFinished: false,
      ebookProgress: nil, ebookLocation: nil, hideFromContinueListening: false,
      serverUpdatedAt: Date(timeIntervalSince1970: 4_000),
      resolution: .init(audioPosition: .applyServer, ebookPosition: .keepLocal, sharedFinish: .keepLocal))

    #expect(try await book.stored().readingAnchorJSON == Self.anchor)
  }
}
