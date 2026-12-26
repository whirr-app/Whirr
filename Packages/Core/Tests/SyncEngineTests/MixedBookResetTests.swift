import Foundation
import GRDB
import Persistence
import TestSupport
import Testing

@testable import ABSApi
@testable import SyncEngine

/// Resetting one format of a mixed-format book deletes the row both share, then puts the other
/// format's place back. The row that makes is stamped when it arrives, which must not outrank what
/// any device did after the reset and has yet to send. After an audio reset it gets the time of the
/// reset, and no earlier, or another device's older listening could bring back what was reset. After an
/// ebook reset it keeps the deleted row's time, so the audiobook is unaffected.
@Suite("Resetting one format of a book used before or after it, before the reset is sent")
struct MixedBookResetTests {
  struct Case: Sendable, CustomTestStringConvertible {
    var medium: ProgressResetMedium
    var listens: Bool
    var reads: Bool
    var ago: TimeInterval

    var testDescription: String {
      let after = [listens ? "listened" : nil, reads ? "read" : nil].compactMap(\.self).joined(separator: " and ")
      return "\(medium) reset, then \(after) \(Int(ago)) s ago"
    }

    static let all: [Case] = [ProgressResetMedium.audio, .ebook].flatMap { medium in
      [(true, false), (false, true), (true, true)].flatMap { after in
        [30, 1000].map { Case(medium: medium, listens: after.0, reads: after.1, ago: $0) }
      }
    }
  }

  private static let now = MixedBookServer.now

  @Test(arguments: Case.all) func laterPlacesSurviveADelayedReset(_ example: Case) async throws {
    let server = MixedBookServer(row: .old, now: Self.now)
    let harness = try await makeHarness(server)
    try await reset(harness, example.medium, ago: example.ago + 40)
    if example.reads { try await readMixedBook(harness, ago: example.ago + 20) }
    if example.listens { try await listenToMixedBook(harness, ago: example.ago) }

    try await drain(harness, now: Self.now)

    let row = try #require(server.row.value)
    #expect(row.lastUpdate >= Self.now.addingTimeInterval(-example.ago - 40), "older places elsewhere must still lose")
    #expect(row.currentTime == (example.listens ? 500 : example.medium == .audio ? 0 : 100))
    #expect(row.ebookProgress == (example.reads ? 0.4 : example.medium == .ebook ? 0 : 0.1))
    #expect(try queuedCount(harness) == 0)
  }

  /// The first request puts the place back and the second, which gives it the right time, is lost,
  /// or only its reply is. Nothing done since may reach the server in between.
  @Test(arguments: [ProgressResetMedium.audio, .ebook], [true, false])
  func aLostSecondRestoreRequestIsRepaired(medium: ProgressResetMedium, arrives: Bool) async throws {
    let server = MixedBookServer(row: .old, now: Self.now)
    if arrives { server.unansweredPatch.value = 2 } else { server.failingPatch.value = 2 }
    let harness = try await makeHarness(server)
    try await reset(harness, medium, ago: 1100)
    try await listenToMixedBook(harness, ago: 1000)

    try await drain(harness, now: Self.now)
    #expect(server.row.value?.currentTime == (medium == .audio ? 0 : 100), "the reset is not finished")
    try await drain(harness, now: Self.now.addingTimeInterval(BackoffPolicy.baseDelay))

    #expect(server.row.value?.currentTime == 500)
    #expect(server.row.value?.ebookProgress == (medium == .audio ? 0.1 : 0))
    #expect(try queuedCount(harness) == 0)
  }

  /// The reset puts back the listening place the server holds, so this device's must get there first.
  @Test(arguments: [true, false]) func listeningBeforeAnEbookResetIsKept(andAfterIt: Bool) async throws {
    let server = MixedBookServer(row: .old, now: Self.now)
    let harness = try await makeHarness(server)
    try await listenToMixedBook(harness, ago: 1000, session: "before", sequence: 10)
    try await reset(harness, .ebook, ago: 500)
    if andAfterIt { try await listenToMixedBook(harness, ago: 200, session: "after", sequence: 30) }

    try await drain(harness, now: Self.now)

    #expect(server.row.value?.currentTime == 500)
    #expect(server.row.value?.ebookProgress == 0)
    #expect(try queuedCount(harness) == 0)
  }

  /// Another device's listening from before an audio reset would be taken as newer than the restored
  /// page if that kept its own, older time.
  @Test func anAudioResetIsNotOlderThanListeningItReplaced() async throws {
    let server = MixedBookServer(row: .old, now: Self.now)
    let harness = try await makeHarness(server)
    try await listenToMixedBook(harness, ago: 1000)
    try await reset(harness, .audio, ago: 500)

    try await drain(harness, now: Self.now)

    let row = try #require(server.row.value)
    #expect(row.currentTime == 0)
    #expect(row.ebookProgress == 0.1)
    #expect(row.lastUpdate >= Self.now.addingTimeInterval(-500))
    #expect(try queuedCount(harness) == 0)
  }

  /// The restored row has been given an earlier time so that this device's later page can follow, and
  /// that page is still to arrive.
  @Test func olderListeningElsewhereStillLosesToAReset() async throws {
    let server = MixedBookServer(row: .old, now: Self.now)
    server.failingPatch.value = 3
    let harness = try await makeHarness(server)
    try await reset(harness, .audio, ago: 500)
    try await readMixedBook(harness, ago: 200)
    try await drain(harness, now: Self.now)
    #expect(server.row.value?.lastUpdate == Self.now.addingTimeInterval(-500))

    server.receiveListeningFromElsewhere(ago: 700, place: 300)

    #expect(server.row.value?.currentTime == 0)
  }

  /// The audio reset withholds the listening the ebook reset would otherwise wait for.
  @Test func bothFormatsResetAfterListeningStillDrain() async throws {
    let server = MixedBookServer(row: .old, now: Self.now)
    let harness = try await makeHarness(server)
    try await listenToMixedBook(harness, ago: 1000)
    try await reset(harness, .ebook, ago: 800)
    try await reset(harness, .audio, ago: 600)
    try await harness.intents.setProgressAsync(
      itemID: ProgressResetHarness.serverItemID, currentTime: 3600, isFinished: true, originKey: "fixture-client")

    try await drain(harness, now: Self.now)
    try await drain(harness, now: Self.now)

    #expect(server.row.value?.currentTime == 3600)
    #expect(server.row.value?.ebookProgress == 0)
    #expect(try queuedCount(harness) == 0)
  }

  /// Another device listened between the two requests. The row is no longer only the restored place,
  /// so it keeps its time and the older listening here loses to it.
  @Test func aRestoredRowAnotherDeviceHasUsedKeepsItsTime() async throws {
    let server = MixedBookServer(row: .old, now: Self.now)
    server.failingPatch.value = 2
    let harness = try await makeHarness(server)
    try await reset(harness, .audio, ago: 1100)
    try await listenToMixedBook(harness, ago: 1000)
    try await drain(harness, now: Self.now)
    server.row.withValue { $0?.currentTime = 300 }

    try await drain(harness, now: Self.now.addingTimeInterval(BackoffPolicy.baseDelay))

    #expect(server.row.value?.currentTime == 300)
    #expect(server.row.value?.lastUpdate == Self.now)
  }

  /// The device that asked for the reset was not used again before sending it, so only the time on the
  /// restored row can tell another device's later listening from its earlier.
  @Test(arguments: [30, 1000] as [TimeInterval])
  func laterListeningElsewhereWinsOverAnAudioReset(ago: TimeInterval) async throws {
    let server = MixedBookServer(row: .old, now: Self.now)
    let harness = try await makeHarness(server)
    try await reset(harness, .audio, ago: ago)
    try await drain(harness, now: Self.now)
    #expect(server.row.value?.currentTime == 0)
    #expect(server.row.value?.ebookProgress == 0.1)
    #expect(server.row.value?.lastUpdate == Self.now.addingTimeInterval(-ago))
    #expect(try queuedCount(harness) == 0)

    server.receiveListeningFromElsewhere(ago: ago + 10, place: 200)
    #expect(server.row.value?.currentTime == 0, "listening from before the reset must still lose")

    server.receiveListeningFromElsewhere(ago: ago - 10, place: 300)
    #expect(server.row.value?.currentTime == 300)
  }

  /// Resetting the ebook must not affect the audiobook: listening another device did before the reset
  /// or after it, and has yet to send, fares as if there had been no reset.
  @Test(arguments: [1010, 990] as [TimeInterval], [true, false])
  func anEbookResetLeavesListeningElsewhereAlone(heardAgo: TimeInterval, recordsItsTime: Bool) async throws {
    let server = MixedBookServer(row: .old, now: Self.now)
    let harness = try await makeHarness(server)
    try await reset(harness, .ebook, ago: 1000)
    if recordsItsTime == false {
      try await harness.database.writeAsync { db in
        try db.execute(sql: "UPDATE outboxOperation SET reachedAt = NULL")
      }
    }
    try await drain(harness, now: Self.now)
    #expect(server.row.value?.currentTime == 100)
    #expect(server.row.value?.ebookProgress == 0)
    #expect(server.row.value?.lastUpdate == MixedBookServer.Row.old.lastUpdate)
    #expect(try queuedCount(harness) == 0)

    server.receiveListeningFromElsewhere(ago: 10_010, place: 50)
    #expect(server.row.value?.currentTime == 100, "older than the place the server already had")

    server.receiveListeningFromElsewhere(ago: heardAgo, place: 200)
    #expect(server.row.value?.currentTime == 200)
  }

  /// A finished audiobook keeps its place at the end. The restored row must stay unfinished on the
  /// server, as it is on this device, so neither write may send a finish, or the length that lets the
  /// server work one out ("Whirr's PATCH creates a row with no duration").
  @Test func anEbookResetOfAFinishedAudiobookKeepsItsPlaceAndSendsNoFinish() async throws {
    var finished = MixedBookServer.Row.old
    finished.currentTime = 7195
    finished.isFinished = true
    let server = MixedBookServer(row: finished, now: Self.now)
    let harness = try await makeHarness(server)
    try await reset(harness, .ebook, ago: 1000)
    try await drain(harness, now: Self.now)

    #expect(server.row.value?.currentTime == 7195)
    #expect(server.row.value?.lastUpdate == finished.lastUpdate)
    let writes = server.http.requests.filter { $0.method == .patch }
    #expect(writes.count == 2)
    for write in writes {
      let body = try #require(JSONSerialization.jsonObject(with: write.body ?? Data()) as? [String: Any])
      #expect(body["isFinished"] == nil)
      #expect(body["duration"] == nil)
    }
    let row = try #require(
      await harness.dao.fetchCurrentAsync(accountId: harness.accountId, identity: .item(itemId: harness.itemId)))
    #expect(row.isFinished == false)
    #expect(try queuedCount(harness) == 0)
  }

  /// What leaving the audiobook's time alone costs: the row has one time for both formats, so a page
  /// another device reached before an ebook reset, and sends after it, is taken as newer than the row.
  @Test(arguments: [(ProgressResetMedium.ebook, 0.4), (.audio, 0.1)])
  func aPageReachedElsewhereBeforeAResetArrivesLate(medium: ProgressResetMedium, page: Double) async throws {
    let server = MixedBookServer(row: .old, now: Self.now)
    let here = try await makeHarness(server)
    let elsewhere = try await makeHarness(server)
    try await readMixedBook(elsewhere, ago: 1010)
    try await reset(here, medium, ago: 1000)
    try await drain(here, now: Self.now)

    try await drain(elsewhere, now: Self.now)

    #expect(server.row.value?.ebookProgress == page)
    #expect(server.row.value?.currentTime == (medium == .audio ? 0 : 100))
    #expect(try queuedCount(elsewhere) == 0)
  }

  /// Older versions did not record when a reset was asked for, so the place keeps its arrival time.
  @Test func aResetQueuedByAnOlderVersionRestoresOnce() async throws {
    let server = MixedBookServer(row: .old, now: Self.now)
    let harness = try await makeHarness(server)
    try await reset(harness, .audio, ago: 1000)
    try await harness.database.writeAsync { db in
      try db.execute(sql: "UPDATE outboxOperation SET reachedAt = NULL")
    }

    try await drain(harness, now: Self.now)

    #expect(server.http.requests.filter { $0.method == .patch }.count == 1)
    #expect(server.row.value?.ebookProgress == 0.1)
    #expect(server.row.value?.lastUpdate == Self.now)
    #expect(try queuedCount(harness) == 0)
  }

  // MARK: - Fixtures

  private func makeHarness(_ server: MixedBookServer) async throws -> ProgressResetHarness {
    try await makeProgressResetHarness(
      http: server.http, seedCurrentTime: 100, seedEbookProgress: 0.1, seedServerProgressId: "row-1")
  }

  private func reset(
    _ harness: ProgressResetHarness, _ medium: ProgressResetMedium, ago: TimeInterval
  ) async throws {
    let itemID = ProgressResetHarness.serverItemID
    let intents = try ItemProgressIntentStore(database: harness.database) { Self.now.addingTimeInterval(-ago) }
    if medium == .audio {
      try await intents.resetProgressAsync(itemID: itemID, originKey: "fixture-client")
    } else {
      try await intents.resetEbookProgressAsync(itemID: itemID, originKey: "fixture-client")
    }
  }

  private func drain(_ harness: ProgressResetHarness, now: Date) async throws {
    await harness.drainer.drainOutbox(now: now, randomUnit: { 1 })
    await harness.drainer.drainLocalSessionUploads(now: now, randomUnit: { 1 })
  }

  private func queuedCount(_ harness: ProgressResetHarness) throws -> Int {
    try harness.database.read { db in try OutboxOperationRecord.fetchCount(db) }
  }
}
