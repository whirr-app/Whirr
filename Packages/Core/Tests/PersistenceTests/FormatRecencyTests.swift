import Foundation
import GRDB
import TestSupport
import Testing

@testable import Persistence

/// v111's `lastListenedAt` and `lastReadAt`: which format was used last.
/// Only listening, here or pulled from elsewhere, stamps listening; only a moved reading fraction
/// stamps reading.
@Suite struct FormatRecencyTests {
  private static let serverItemID = "book-1"
  private static let origin = "device"

  private struct Book {
    let database: AppDatabase
    let accountID: Int64
    let itemRowID: Int64
    let sessions: PlaybackSessionStore
    let progress: MediaProgressDAO
    let intents: ItemProgressIntentStore
    let reading: DefaultLibraryReading

    init() async throws {
      database = try AppDatabase.inMemory()
      let database = database
      let (accountID, libraryID) = try await database.writeAsync { db in
        var account = AccountRecord(
          clientUUID: FormatRecencyTests.origin, serverBaseURL: "https://example.test",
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
        serverItemId: FormatRecencyTests.serverItemID, durationSeconds: 36_000)
      sessions = PlaybackSessionStore(database: database, outbox: try OutboxStore(database: database))
      progress = MediaProgressDAO(database: database)
      intents = try ItemProgressIntentStore(database: database)
      reading = DefaultLibraryReading(database: database)
    }

    var identity: MediaProgressIdentity { .item(itemId: itemRowID) }

    func stored() async throws -> MediaProgressRecord {
      try #require(await progress.fetchCurrentAsync(accountId: accountID, identity: identity))
    }

    func startSession() throws -> Int64 {
      try sessions.startSession(
        accountId: accountID, clientSessionId: UUID().uuidString, itemId: itemRowID,
        startedAt: Date(timeIntervalSince1970: 1_000)
      ).id!
    }

    func tick(_ session: Int64, at position: Double, listened: Double, now: Double, sequence: Int64)
      throws
    {
      _ = try sessions.recordTick(
        sessionId: session,
        tick: PlaybackTick(
          globalPosition: position, isFinished: false, deltaSecondsSinceLastTick: listened,
          localSequence: sequence, originKey: FormatRecencyTests.origin, segmentKey: "seg",
          now: Date(timeIntervalSince1970: now)))
    }

    func read(_ fraction: Double, now: Double) async throws {
      _ = try await progress.writeEbookPositionAndEnqueueAsync(
        accountId: accountID, identity: identity, entityKey: FormatRecencyTests.serverItemID,
        readingPositionJSON: "{\"href\":\"chapter.xhtml\"}", ebookProgress: fraction,
        ebookLocation: nil, originKey: FormatRecencyTests.origin,
        now: Date(timeIntervalSince1970: now))
    }

    func pull(ebookProgress: Double?, currentTime: Double?, at updated: Double) async throws {
      try await progress.applyServerCompositeResolutionAsync(
        accountId: accountID, identity: identity, currentTime: currentTime, isFinished: false,
        ebookProgress: ebookProgress, ebookLocation: nil, hideFromContinueListening: false,
        serverUpdatedAt: Date(timeIntervalSince1970: updated),
        resolution: .init(
          audioPosition: currentTime == nil ? .keepLocal : .applyServer,
          ebookPosition: ebookProgress == nil ? .keepLocal : .applyServer,
          sharedFinish: .keepLocal))
    }
  }

  @Test func aTickThatListenedStampsListening() async throws {
    let book = try await Book()
    try book.tick(try book.startSession(), at: 100, listened: 10, now: 2_000, sequence: 1)

    let stored = try await book.stored()
    #expect(stored.lastListenedAt == Date(timeIntervalSince1970: 2_000))
    #expect(stored.lastReadAt == nil)
  }

  /// A pause writes its tick at once; it listened nothing, so a pause after reading is not
  /// listening.
  @Test func aTickThatListenedNothingLeavesListening() async throws {
    let book = try await Book()
    let session = try book.startSession()
    try book.tick(session, at: 100, listened: 10, now: 2_000, sequence: 1)
    try book.tick(session, at: 100, listened: 0, now: 3_000, sequence: 2)

    #expect(try await book.stored().lastListenedAt == Date(timeIntervalSince1970: 2_000))
  }

  @Test func readingStampsReadingAndLeavesListening() async throws {
    let book = try await Book()
    try book.tick(try book.startSession(), at: 100, listened: 10, now: 2_000, sequence: 1)
    try await book.read(0.3, now: 3_000)

    let stored = try await book.stored()
    #expect(stored.lastReadAt == Date(timeIntervalSince1970: 3_000))
    #expect(stored.lastListenedAt == Date(timeIntervalSince1970: 2_000))
  }

  @Test func markingPlayedIsNotListening() async throws {
    let book = try await Book()
    try book.intents.setProgress(
      itemID: Self.serverItemID, currentTime: 36_000, isFinished: true, originKey: Self.origin)

    #expect(try await book.stored().lastListenedAt == nil)
  }

  @Test func eachResetForgetsItsOwnFormat() async throws {
    let book = try await Book()
    try book.tick(try book.startSession(), at: 100, listened: 10, now: 2_000, sequence: 1)
    try await book.read(0.3, now: 3_000)

    try book.intents.resetEbookProgress(itemID: Self.serverItemID, originKey: Self.origin)
    var stored = try await book.stored()
    #expect(stored.lastReadAt == nil)
    #expect(stored.lastListenedAt == Date(timeIntervalSince1970: 2_000))

    try book.intents.resetProgress(itemID: Self.serverItemID, originKey: Self.origin)
    stored = try await book.stored()
    #expect(stored.lastListenedAt == nil)
  }

  @Test func readingPulledFromTheServerStampsReadingAtItsServerTime() async throws {
    let book = try await Book()
    try await book.read(0.3, now: 3_000)
    try await book.pull(ebookProgress: 0.5, currentTime: nil, at: 4_000)

    #expect(try await book.stored().lastReadAt == Date(timeIntervalSince1970: 4_000))
  }

  @Test func anEchoOfThisDevicesReadingLeavesTheStamp() async throws {
    let book = try await Book()
    try await book.read(0.3, now: 3_000)
    try await book.pull(ebookProgress: 0.3, currentTime: nil, at: 4_000)

    #expect(try await book.stored().lastReadAt == Date(timeIntervalSince1970: 3_000))
  }

  /// Opening the book re-writes the restored place, which is not reading.
  @Test func rewritingTheSameFractionLeavesReading() async throws {
    let book = try await Book()
    try await book.read(0.3, now: 3_000)
    try await book.read(0.3, now: 5_000)

    #expect(try await book.stored().lastReadAt == Date(timeIntervalSince1970: 3_000))
    try await book.read(0.31, now: 6_000)
    #expect(try await book.stored().lastReadAt == Date(timeIntervalSince1970: 6_000))
  }

  @Test func listeningPulledFromTheServerStampsListeningAtItsServerTime() async throws {
    let book = try await Book()
    try book.tick(try book.startSession(), at: 100, listened: 10, now: 2_000, sequence: 1)
    try await book.read(0.3, now: 3_000)
    try await book.pull(ebookProgress: nil, currentTime: 500, at: 4_000)

    let stored = try await book.stored()
    #expect(stored.lastListenedAt == Date(timeIntervalSince1970: 4_000))
    #expect(stored.lastReadAt == Date(timeIntervalSince1970: 3_000))
  }

  @Test func anEchoOfThisDevicesListeningLeavesTheStamp() async throws {
    let book = try await Book()
    try book.tick(try book.startSession(), at: 100, listened: 10, now: 2_000, sequence: 1)
    try await book.pull(ebookProgress: nil, currentTime: 100, at: 4_000)

    #expect(try await book.stored().lastListenedAt == Date(timeIntervalSince1970: 2_000))
  }

  @Test func aLatePullNeverMovesListeningBack() async throws {
    let book = try await Book()
    try book.tick(try book.startSession(), at: 100, listened: 10, now: 5_000, sequence: 1)
    try await book.pull(ebookProgress: nil, currentTime: 500, at: 4_000)

    #expect(try await book.stored().lastListenedAt == Date(timeIntervalSince1970: 5_000))
  }

  /// Both policies reject a tie, so a pull that moved both formats offers nothing.
  @Test func aPullMovingBothFormatsStampsBothEqually() async throws {
    let book = try await Book()
    try book.tick(try book.startSession(), at: 100, listened: 10, now: 2_000, sequence: 1)
    try await book.read(0.1, now: 2_500)
    try await book.pull(ebookProgress: 0.4, currentTime: 9_000, at: 4_000)

    let stored = try await book.stored()
    #expect(stored.lastListenedAt == Date(timeIntervalSince1970: 4_000))
    #expect(stored.lastReadAt == Date(timeIntervalSince1970: 4_000))
  }

  /// A fresh sign-in's first pull counts as listening when there is audio progress.
  @Test func aPullOntoAMissingRowStampsListening() async throws {
    let book = try await Book()
    try await book.pull(ebookProgress: nil, currentTime: 500, at: 4_000)

    let stored = try await book.stored()
    #expect(stored.lastListenedAt == Date(timeIntervalSince1970: 4_000))
    #expect(stored.lastReadAt == nil)
  }

  /// A remote reset or mark-unfinished forces the time to zero; that is not listening.
  @Test func aPullToZeroStampsNothing() async throws {
    let fresh = try await Book()
    try await fresh.pull(ebookProgress: nil, currentTime: 0, at: 4_000)
    #expect(try await fresh.stored().lastListenedAt == nil)

    let book = try await Book()
    try book.tick(try book.startSession(), at: 100, listened: 10, now: 2_000, sequence: 1)
    try await book.pull(ebookProgress: nil, currentTime: 0, at: 4_000)
    #expect(try await book.stored().lastListenedAt == Date(timeIntervalSince1970: 2_000))
  }

  @Test func formatRecencyCarriesBothPositionsAndTheLength() async throws {
    let book = try await Book()
    try book.tick(try book.startSession(), at: 7_200, listened: 10, now: 2_000, sequence: 1)
    try await book.read(0.1, now: 1_500)

    #expect(
      book.reading.currentFormatRecency(itemId: Self.serverItemID)
        == StoredFormatRecency(
          lastListenedAt: Date(timeIntervalSince1970: 2_000),
          lastReadAt: Date(timeIntervalSince1970: 1_500), audioPosition: 7_200,
          durationSeconds: 36_000, ebookProgress: 0.1))
    #expect(book.reading.currentFormatRecency(itemId: "another") == nil)
  }

  /// A Play with no finished state of its own refuses on the row's.
  @Test func formatRecencyCarriesTheRowsFinishedFlag() async throws {
    let book = try await Book()
    try book.tick(try book.startSession(), at: 7_200, listened: 10, now: 2_000, sequence: 1)
    #expect(book.reading.currentFormatRecency(itemId: Self.serverItemID)?.isFinished == false)

    try book.intents.setProgress(
      itemID: Self.serverItemID, currentTime: 36_000, isFinished: true, originKey: Self.origin)

    #expect(book.reading.currentFormatRecency(itemId: Self.serverItemID)?.isFinished == true)
  }

  /// Both formats' chapter maps come with the recency, in
  /// order, so the offers can compare places chapter by chapter.
  @Test func formatRecencyCarriesBothChapterMaps() async throws {
    let book = try await Book()
    try book.tick(try book.startSession(), at: 7_200, listened: 10, now: 2_000, sequence: 1)
    let chapters = [
      StoredItemChapter(serverChapterId: 0, position: 0, start: 0, end: 600, title: "Prologue"),
      StoredItemChapter(serverChapterId: 1, position: 1, start: 600, end: 36_000, title: nil),
    ]
    try ItemChapterStore(database: book.database)
      .replace(accountId: book.accountID, itemId: book.itemRowID, chapters: chapters)
    let contents = [
      StoredEbookTOCEntry(
        position: 0, title: "Prologue", href: "a.xhtml", depth: 0, startProgression: 0.02),
      StoredEbookTOCEntry(
        position: 1, title: "Chapter 1", href: "b.xhtml", depth: 0, startProgression: nil),
    ]
    try await DefaultEbookTableOfContentsAccess(database: book.database)
      .storeTableOfContents(contents, itemId: Self.serverItemID)

    let recency = try #require(book.reading.currentFormatRecency(itemId: Self.serverItemID))
    #expect(recency.audioChapters == chapters)
    #expect(recency.ebookContents == contents)
  }

  @Test func formatRecencyWithoutChapterMapsCarriesEmptyLists() async throws {
    let book = try await Book()
    try book.tick(try book.startSession(), at: 7_200, listened: 10, now: 2_000, sequence: 1)
    let recency = try #require(book.reading.currentFormatRecency(itemId: Self.serverItemID))
    #expect(recency.audioChapters.isEmpty)
    #expect(recency.ebookContents.isEmpty)
  }
}
