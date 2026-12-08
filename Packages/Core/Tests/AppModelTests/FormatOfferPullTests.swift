import Foundation
import GRDB
import TestSupport
import Testing

@testable import AppModel
@testable import Persistence

/// Listening elsewhere counts, end to end through the real store: a pull
/// of audio listened on another device after this phone's reading makes Read offer.
@Suite struct FormatOfferPullTests {
  @Test func listeningPulledAfterLocalReadingOffersRead() async throws {
    let database = try AppDatabase.inMemory()
    let (accountID, libraryID) = try await database.writeAsync { db in
      var account = AccountRecord(
        clientUUID: "device", serverBaseURL: "https://example.test", serverUserId: "user",
        serverVersion: "2.26.0")
      try account.insert(db)
      var library = LibraryRecord(
        accountId: account.id!, serverLibraryId: "lib", mediaType: "book", name: "Books")
      try library.insert(db)
      return (account.id!, library.id!)
    }
    let itemRowID = try await PersistenceFixtures.insertItem(
      database, accountId: accountID, libraryId: libraryID, serverItemId: "book-1",
      durationSeconds: 36_000)
    let progress = MediaProgressDAO(database: database)
    let reading = DefaultLibraryReading(database: database)
    let identity = MediaProgressIdentity.item(itemId: itemRowID)

    _ = try await progress.writeEbookPositionAndEnqueueAsync(
      accountId: accountID, identity: identity, entityKey: "book-1",
      readingPositionJSON: "{\"href\":\"chapter.xhtml\"}", ebookProgress: 0.1,
      ebookLocation: nil, originKey: "device", now: Date(timeIntervalSince1970: 3_000))
    let inputs = { () throws -> ReaderPickUpOfferInputs in
      ReaderPickUpOfferInputs(
        try #require(reading.currentFormatRecency(itemId: "book-1")), isAudioDownloaded: true)
    }
    #expect(PickUpOfferPolicy.shouldOffer(try inputs()) == false)

    try await progress.applyServerCompositeResolutionAsync(
      accountId: accountID, identity: identity, currentTime: 9_000, isFinished: false,
      ebookProgress: nil, ebookLocation: nil, hideFromContinueListening: false,
      serverUpdatedAt: Date(timeIntervalSince1970: 4_000),
      resolution: .init(audioPosition: .applyServer, ebookPosition: .keepLocal, sharedFinish: .keepLocal))

    let pulled = try inputs()
    #expect(PickUpOfferPolicy.shouldOffer(pulled))
    // 0.25 against 0.1 of ten hours is 90 minutes.
    #expect(pulled.gap.map(FormatGap.phrase) == "about 1 hr 30 min")
  }
}
