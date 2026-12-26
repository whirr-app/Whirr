import Foundation
import GRDB
import Persistence
import TestSupport
import Testing

@testable import ABSApi
@testable import SyncEngine

/// Every time the progress pipeline records or compares comes from an injectable clock, so a test
/// (the sync simulator above all) can run days of history without waiting for them.
@Suite struct SyncClockInjectionTests {
  private static let instant = Date(timeIntervalSince1970: 1_750_000_000)

  private func onlyOperation(in database: AppDatabase) throws -> OutboxOperationRecord {
    let rows = try database.read { try OutboxOperationRecord.fetchAll($0) }
    try #require(rows.count == 1)
    return rows[0]
  }

  @Test func aFinishAndAnEbookPositionAreStampedFromTheCoordinatorsClock() async throws {
    let h = try await LocalSessionUploadHarness()
    let items = try ItemProgressCoordinator(database: h.database, now: { Self.instant })

    try await items.markAsFinished(itemID: "item_fixture", episodeID: nil, duration: 6_000)

    #expect(try onlyOperation(in: h.database).reachedAt == Self.instant)
    let progress = try #require(try h.database.read { try MediaProgressRecord.fetchOne($0) })
    #expect(progress.finishedAt == Self.instant)

    _ = try await h.database.writeAsync { try OutboxOperationRecord.deleteAll($0) }
    try await items.writeEbookPosition(
      itemID: "item_fixture", readingPositionJSON: "{}", ebookProgress: 0.4, ebookLocation: nil)
    #expect(try onlyOperation(in: h.database).reachedAt == Self.instant)
  }

  @Test func keepingLocalProgressIsStampedFromTheResolutionCentersClock() async throws {
    let h = try await ResolutionCenterHarness()
    let conflictId = try h.seedProgressConflict(localCurrentTime: 700, serverCurrentTime: 1)
    let center = ResolutionCenter(
      database: h.database, outboxStore: h.outbox, downloadStore: h.downloads.downloadStore,
      downloadCoordinator: h.downloads.coordinator, client: h.client, now: { Self.instant })

    try await center.keepLocalProgress(conflictId: conflictId)

    #expect(try onlyOperation(in: h.database).reachedAt == Self.instant)
  }

  /// The clamp reads the drainer's clock when it runs. The pass's own `now` is the same in both
  /// cases, so only the clock can decide whether this upload looks ten minutes ahead.
  @Test(arguments: [(clockLead: 600.0, uploads: 1), (clockLead: 0, uploads: 0)])
  func anUploadIsClampedAgainstTheDrainersClock(clockLead: TimeInterval, uploads: Int) async throws {
    let h = try await LocalSessionUploadHarness()
    try h.observedServerTime.recordObservation(
      accountId: h.accountId, offsetSeconds: 0, observedAt: Self.instant)
    let reachedAt = Self.instant.addingTimeInterval(600)
    let session = try h.sessionStore.startSession(
      accountId: h.accountId, clientSessionId: "open-session", itemId: h.itemRowId, duration: 6_000,
      startedAt: Self.instant, isOffline: true)
    _ = try h.sessionStore.recordLocalTick(
      sessionId: try #require(session.id),
      tick: PlaybackTick(
        globalPosition: 30, isFinished: false, deltaSecondsSinceLastTick: 30, localSequence: 1,
        originKey: "device-uuid", segmentKey: "seg-1", now: reachedAt))
    let drainer = OutboxDrainer(
      outboxStore: h.outbox, database: h.database, absClient: h.client, account: h.account,
      accountId: h.accountId, clock: { Self.instant.addingTimeInterval(clockLead) })

    await drainer.drainOutbox(now: reachedAt)

    #expect(await h.http.requests(forPath: LocalSessionUploadHarness.localAllPath).count == uploads)
  }
}
