import Foundation
import Persistence
import TestSupport
import Testing

@testable import ABSApi
@testable import SyncEngine

/// A mixed-format book has one server row and one `lastUpdate` for its listening and reading places.
/// Whirr's own reading must not make the server refuse its own listening, nor the reverse.
@Suite("Reading and listening to the same book")
struct ReadingAndListeningTests {
  struct Case: Sendable, CustomTestStringConvertible {
    var hasRow: Bool
    var listenedAgo: TimeInterval
    var readAgo: TimeInterval
    var uploadsFirst: Bool

    var testDescription: String {
      "\(hasRow ? "row" : "no row"), listened \(Int(listenedAgo)) s ago, read \(Int(readAgo)) s ago"
        + (uploadsFirst ? ", uploads drained first" : "")
    }

    /// Either order, on either side of the two-minute limit past which a reading is checked first.
    static let all: [Case] = [true, false].flatMap { hasRow in
      [(2000, 1000), (1000, 2000), (60, 30), (30, 60)].flatMap { ago in
        [false, true].map {
          Case(hasRow: hasRow, listenedAgo: ago.0, readAgo: ago.1, uploadsFirst: $0)
        }
      }
    }
  }

  private static let now = MixedBookServer.now

  @Test(arguments: Case.all) func bothPlacesReachTheServer(_ example: Case) async throws {
    let server = MixedBookServer(row: example.hasRow ? .old : nil, now: Self.now)
    let harness = try await makeProgressResetHarness(http: server.http)
    if example.listenedAgo > example.readAgo {
      try await listenToMixedBook(harness, ago: example.listenedAgo)
      try await readMixedBook(harness, ago: example.readAgo)
    } else {
      try await readMixedBook(harness, ago: example.readAgo)
      try await listenToMixedBook(harness, ago: example.listenedAgo)
    }

    if example.uploadsFirst { await harness.drainer.drainLocalSessionUploads(now: Self.now, randomUnit: { 1 }) }
    await harness.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })
    await harness.drainer.drainLocalSessionUploads(now: Self.now, randomUnit: { 1 })

    let row = try #require(server.row.value)
    #expect(row.currentTime == 500)
    #expect(row.ebookProgress == 0.4)
    // Another device adopts only a row newer than the one it holds, and an older write of its own
    // must lose to this one.
    #expect(row.lastUpdate >= Self.now.addingTimeInterval(-min(example.listenedAgo, example.readAgo)))
    #expect(try queuedCount(harness) == 0)
  }

  /// The first request creates the row and the second, which gives it the right time, is lost.
  @Test func aLostSecondReadingRequestIsRepaired() async throws {
    let server = MixedBookServer(row: nil, now: Self.now)
    server.failingPatch.value = 2
    let harness = try await makeProgressResetHarness(http: server.http)
    try await readMixedBook(harness, ago: 2000)
    try await listenToMixedBook(harness, ago: 1000)

    await harness.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })
    await harness.drainer.drainLocalSessionUploads(now: Self.now, randomUnit: { 1 })
    let retry = Self.now.addingTimeInterval(BackoffPolicy.baseDelay)
    await harness.drainer.drainOutbox(now: retry, randomUnit: { 1 })

    #expect(server.row.value?.currentTime == 500)
    #expect(server.row.value?.ebookProgress == 0.4)
    #expect(try queuedCount(harness) == 0)
  }

  /// Another device read between this one's listening and its reading, and sends its page last. The
  /// newest page must win, so this device's must carry its real time.
  @Test func anOlderPageElsewhereCannotReplaceThisDevicesNewerOne() async throws {
    let server = MixedBookServer(row: .old, now: Self.now)
    let harness = try await makeProgressResetHarness(http: server.http)
    try await listenToMixedBook(harness, ago: 3000)
    try await readMixedBook(harness, ago: 1000)
    await harness.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })
    await harness.drainer.drainLocalSessionUploads(now: Self.now, randomUnit: { 1 })

    let other = try await makeProgressResetHarness(http: server.http)
    try await readMixedBook(other, ago: 2000, progress: 0.2)
    await other.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })

    #expect(server.row.value?.currentTime == 500)
    #expect(server.row.value?.ebookProgress == 0.4)
  }

  /// Another device read after this listening, which the server therefore refuses. The
  /// row's time must still move forward, or that device would never adopt this one's page.
  @Test func aNewerPageMovesTheRowForwardWhenItsListeningIsRefused() async throws {
    let readElsewhere = MixedBookServer.Row(
      currentTime: 0, ebookProgress: 0.2, lastUpdate: Self.now.addingTimeInterval(-1500))
    let server = MixedBookServer(row: readElsewhere, now: Self.now)
    let harness = try await makeProgressResetHarness(http: server.http)
    try await listenToMixedBook(harness, ago: 2000)
    try await readMixedBook(harness, ago: 1000)

    await harness.drainer.drainLocalSessionUploads(now: Self.now, randomUnit: { 1 })
    await harness.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })

    #expect(server.row.value?.ebookProgress == 0.4)
    #expect(server.row.value?.lastUpdate == Self.now.addingTimeInterval(-1000))
  }

  /// Another device reset the reading place of a book this one has pulled. The row looks like one
  /// this device's listening made, but its older page must not undo the reset.
  @Test func anOlderPageDoesNotUndoAReadingResetElsewhere() async throws {
    let reset = MixedBookServer.Row(
      currentTime: 300, ebookProgress: 0, lastUpdate: Self.now.addingTimeInterval(-1000))
    let server = MixedBookServer(row: reset, now: Self.now)
    let harness = try await makeProgressResetHarness(http: server.http)
    try await readMixedBook(harness, ago: 2000)
    try await harness.database.writeAsync { db in
      try db.execute(sql: "UPDATE mediaProgress SET currentTime = 300, serverProgressId = 'row-0'")
    }

    await harness.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })

    #expect(server.row.value?.ebookProgress == 0)
    #expect(try queuedCount(harness) == 0)
  }

  /// A finish pressed after the page was read must not overtake it while the page waits.
  @Test func aFinishWaitsBehindAWaitingPage() async throws {
    let server = MixedBookServer(row: .old, now: Self.now)
    let harness = try await makeProgressResetHarness(http: server.http)
    try await listenToMixedBook(harness, ago: 2000)
    try await readMixedBook(harness, ago: 1000)
    _ = try harness.store.enqueueSharedFinish(
      accountId: harness.accountId, entityKey: ProgressResetHarness.serverItemID, localSequence: 20)

    await harness.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })
    #expect(try queuedCount(harness) == 3)
    await harness.drainer.drainLocalSessionUploads(now: Self.now, randomUnit: { 1 })

    #expect(server.row.value?.currentTime == 500)
    #expect(server.row.value?.ebookProgress == 0.4)
    #expect(try queuedCount(harness) == 0)
  }

  /// The reset is queued behind the page, and withholds the listening the page would wait for.
  @Test func aResetBehindAWaitingPageStillDrains() async throws {
    let server = MixedBookServer(row: .old, now: Self.now)
    let harness = try await makeProgressResetHarness(
      http: server.http, seedCurrentTime: 100, seedEbookProgress: 0.1, seedServerProgressId: "row-1")
    try await listenToMixedBook(harness, ago: 2000)
    try await readMixedBook(harness, ago: 1000)
    let itemID = ProgressResetHarness.serverItemID
    try await harness.intents.resetProgressAsync(itemID: itemID, originKey: "fixture-client")
    try await harness.intents.setProgressAsync(
      itemID: itemID, currentTime: 3600, isFinished: true, originKey: "fixture-client")

    for _ in 1...2 {
      await harness.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })
      await harness.drainer.drainLocalSessionUploads(now: Self.now, randomUnit: { 1 })
    }

    #expect(try queuedCount(harness) == 0)
    #expect(server.row.value?.currentTime == 3600)
    #expect(server.row.value?.ebookProgress == 0.4)
  }

  /// Listening on both sides of the page: only the newest is compared, so nothing waits in a ring.
  @Test func listeningOnBothSidesOfAPageStillDrains() async throws {
    let server = MixedBookServer(row: .old, now: Self.now)
    let harness = try await makeProgressResetHarness(http: server.http)
    try await listenToMixedBook(harness, ago: 3000, session: "earlier")
    try await readMixedBook(harness, ago: 2000)
    try await listenToMixedBook(harness, ago: 5, closing: false, session: "later", sequence: 30)

    await harness.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })
    await harness.drainer.drainLocalSessionUploads(now: Self.now, randomUnit: { 1 })

    #expect(server.row.value?.currentTime == 500)
    #expect(server.row.value?.ebookProgress == 0.4)
    #expect(try queuedCount(harness) == 0)
  }

  /// The book is still playing, so its listening is an in-progress upload in the ordinary drain.
  @Test(arguments: [true, false]) func readingWhileTheBookPlaysKeepsBoth(hasRow: Bool) async throws {
    let server = MixedBookServer(row: hasRow ? .old : nil, now: Self.now)
    let harness = try await makeProgressResetHarness(http: server.http)
    try await readMixedBook(harness, ago: 1000)
    try await listenToMixedBook(harness, ago: 5, closing: false)

    await harness.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })

    #expect(server.row.value?.currentTime == 500)
    #expect(server.row.value?.ebookProgress == 0.4)
  }

  /// Another device wrote the row after this reading and before this listening.
  @Test func aStaleReadingStillLosesToAnotherDevice() async throws {
    let other = MixedBookServer.Row(
      currentTime: 100, ebookProgress: 0.7, lastUpdate: Self.now.addingTimeInterval(-1500))
    let server = MixedBookServer(row: other, now: Self.now)
    let harness = try await makeProgressResetHarness(http: server.http)
    try await readMixedBook(harness, ago: 2000)
    try await listenToMixedBook(harness, ago: 1000)

    await harness.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })
    await harness.drainer.drainLocalSessionUploads(now: Self.now, randomUnit: { 1 })

    #expect(server.row.value?.currentTime == 500)
    #expect(server.row.value?.ebookProgress == 0.7)
    #expect(try queuedCount(harness) == 0)
  }

  /// Nor must listening held for the user hold a page back.
  @Test func heldListeningDoesNotWithholdAReading() async throws {
    let server = MixedBookServer(row: .old, now: Self.now)
    let harness = try await makeProgressResetHarness(http: server.http)
    try await listenToMixedBook(harness, ago: 1000)
    try await readMixedBook(harness, ago: 500)
    let uploadID = try #require(
      try harness.store.fetchQueuedLocalSessionUploads(accountId: harness.accountId, limit: 1).first?.id)
    try harness.store.transition(operationId: uploadID, to: .needsResolution)

    await harness.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })

    #expect(server.row.value?.ebookProgress == 0.4)
  }

  /// A reading held for the user may never be sent, so it must not hold listening back.
  @Test func aHeldReadingDoesNotWithholdListening() async throws {
    let server = MixedBookServer(row: .old, now: Self.now)
    let harness = try await makeProgressResetHarness(http: server.http)
    try await readMixedBook(harness, ago: 1000)
    try await listenToMixedBook(harness, ago: 500)
    let readingID = try #require(try harness.queuedOperations().first?.id)
    try harness.store.transition(operationId: readingID, to: .needsResolution)

    await harness.drainer.drainLocalSessionUploads(now: Self.now, randomUnit: { 1 })

    #expect(server.row.value?.currentTime == 500)
  }

  // MARK: - Fixtures

  private func queuedCount(_ harness: ProgressResetHarness) throws -> Int {
    try harness.database.read { db in try OutboxOperationRecord.fetchCount(db) }
  }
}
