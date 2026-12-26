import Foundation
import GRDB
import TestSupport
import Testing

@testable import Persistence

/// When a queued write was reached, the activity gate on writes, and the
/// reached-at the merge compares with a pulled row's `lastUpdate`.
@Suite struct ProgressReachedAtTests {
  private struct Fixture {
    let database: AppDatabase
    let accountId: Int64
    let itemId: Int64
    let outbox: OutboxStore
    let store: PlaybackSessionStore
    let dao: MediaProgressDAO
  }

  private func makeFixture() async throws -> Fixture {
    let database = try AppDatabase.inMemory()
    let accountId = try await PersistenceFixtures.insertAccount(database)
    let libraryId = try await database.writeAsync { db -> Int64 in
      var library = LibraryRecord(accountId: accountId, serverLibraryId: "lib-1", mediaType: "book", name: "L")
      try library.insert(db)
      return library.id!
    }
    let itemId = try await PersistenceFixtures.insertItem(database, accountId: accountId, libraryId: libraryId)
    let outbox = try OutboxStore(database: database)
    return Fixture(
      database: database, accountId: accountId, itemId: itemId, outbox: outbox,
      store: PlaybackSessionStore(database: database, outbox: outbox), dao: MediaProgressDAO(database: database))
  }

  private func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_700_000_000 + seconds) }

  private func tick(
    position: Double, delta: Double, sequence: Int64, at now: Date, isActivity: Bool = true
  ) -> PlaybackTick {
    PlaybackTick(
      globalPosition: position, isFinished: false, deltaSecondsSinceLastTick: delta, localSequence: sequence,
      originKey: "device-uuid", segmentKey: "seg-0", now: now, isActivity: isActivity)
  }

  private func outboxRows(_ f: Fixture) throws -> [OutboxOperationRecord] {
    try f.database.read { db in try OutboxOperationRecord.order(Column("id")).fetchAll(db) }
  }

  private func session(_ f: Fixture, _ id: Int64) throws -> PlaybackSessionRecord? {
    try f.database.read { db in try PlaybackSessionRecord.fetchOne(db, key: id) }
  }

  private func onlineSession(_ f: Fixture) throws -> Int64 {
    let id = try #require(
      try f.store.startSession(
        accountId: f.accountId, clientSessionId: "session-1", itemId: f.itemId, startedAt: at(0)
      ).id)
    _ = try f.store.setServerSessionId(sessionId: id, serverSessionId: "server-session-1")
    return id
  }

  // MARK: - Coalescing

  @Test func coalescingKeepsTheLaterReachedAtWhicheverArrivesFirst() async throws {
    let f = try await makeFixture()
    for reachedAt in [at(60), at(30), nil] {
      _ = try f.outbox.enqueueProgress(
        accountId: f.accountId, entityKey: "item-1", podcastEpisodeId: nil,
        coalescingKey: OutboxStore.sessionlessProgressCoalescingKey, localSequence: 1,
        payload: OutboxProgressPayload(
          currentTime: 10, isFinished: nil, accumulatedDeltaSeconds: 0, reachedAt: reachedAt))
    }

    let rows = try outboxRows(f)
    #expect(rows.count == 1)
    #expect(rows.first?.reachedAt == at(60))
  }

  // MARK: - Activity gate

  @Test func anOnlineTickWithActivityStampsTheSessionAndItsSyncRow() async throws {
    let f = try await makeFixture()
    let sessionId = try onlineSession(f)

    _ = try f.store.recordTick(sessionId: sessionId, tick: tick(position: 30, delta: 15, sequence: 1, at: at(30)))

    #expect(try session(f, sessionId)?.lastActivityAt == at(30))
    #expect(try outboxRows(f).map(\.reachedAt) == [at(30)])
  }

  @Test func anOnlineTickWithoutActivitySavesThePositionAndQueuesNothing() async throws {
    let f = try await makeFixture()
    let sessionId = try onlineSession(f)

    _ = try f.store.recordTick(
      sessionId: sessionId, tick: tick(position: 30, delta: 0, sequence: 1, at: at(30), isActivity: false))

    #expect(try outboxRows(f).isEmpty, "opening the player elsewhere must not outrank real listening")
    #expect(try session(f, sessionId)?.lastActivityAt == nil)
    let progress = try f.database.read { db in try MediaProgressRecord.fetchOne(db) }
    #expect(progress?.currentTime == 30)
  }

  @Test func aSessionlessTickWritesOnlyWithActivityAndNeverAssertsUnfinished() async throws {
    let f = try await makeFixture()

    _ = try f.store.recordSessionlessTick(
      accountId: f.accountId, itemId: f.itemId, podcastEpisodeId: nil, serverItemId: "item-1",
      tick: tick(position: 30, delta: 0, sequence: 1, at: at(30), isActivity: false))
    #expect(try outboxRows(f).isEmpty)

    _ = try f.store.recordSessionlessTick(
      accountId: f.accountId, itemId: f.itemId, podcastEpisodeId: nil, serverItemId: "item-1",
      tick: tick(position: 45, delta: 15, sequence: 2, at: at(45)))
    let row = try #require(try outboxRows(f).first)
    #expect(row.coalescingKey == OutboxStore.sessionlessProgressCoalescingKey)
    #expect(row.payloadCurrentTime == 45)
    #expect(row.payloadIsFinished == nil, "an explicit false would un-finish the server row")
    #expect(row.reachedAt == at(45))
  }

  @Test func aSessionThatNeverListenedLeavesNoPositionBehindWhenItIsGone() async throws {
    let f = try await makeFixture()
    let sessionId = try onlineSession(f)

    _ = try f.store.markSessionGone(sessionId: sessionId, now: at(600))

    #expect(try outboxRows(f).isEmpty)
  }

  @Test func aSessionThatListenedPreservesItsPositionReachedAtItsLastActivity() async throws {
    let f = try await makeFixture()
    let sessionId = try onlineSession(f)
    _ = try f.store.recordTick(sessionId: sessionId, tick: tick(position: 30, delta: 15, sequence: 1, at: at(30)))

    _ = try f.store.markSessionGone(sessionId: sessionId, now: at(600))

    let preserved = try outboxRows(f).filter { $0.coalescingKey.hasPrefix(OutboxStore.sessionGoneCoalescingKeyPrefix) }
    #expect(preserved.count == 1)
    #expect(preserved.first?.reachedAt == at(30), "the last listen, not the moment the session was found gone")
    #expect(preserved.first?.payloadIsFinished == nil)
  }

  @Test(arguments: [false, true])
  func onlyActivityTheServerHasNotSeenIsPreservedWhenASessionIsGone(listensAfterTheSync: Bool) async throws {
    let f = try await makeFixture()
    let sessionId = try onlineSession(f)
    _ = try f.store.recordTick(sessionId: sessionId, tick: tick(position: 30, delta: 15, sequence: 1, at: at(30)))
    let operationId = try #require(try outboxRows(f).first?.id)
    try f.store.acknowledgeSync(operationId: operationId, sessionId: sessionId)
    if listensAfterTheSync {
      _ = try f.store.recordTick(sessionId: sessionId, tick: tick(position: 45, delta: 15, sequence: 2, at: at(45)))
    }

    _ = try f.store.markSessionGone(sessionId: sessionId, now: at(600))

    #expect(try outboxRows(f).map(\.payloadCurrentTime) == (listensAfterTheSync ? [45] : []))
  }

  @Test func acknowledgingASyncRecordsTheActivityItCarried() async throws {
    let f = try await makeFixture()
    let sessionId = try onlineSession(f)
    _ = try f.store.recordTick(sessionId: sessionId, tick: tick(position: 30, delta: 15, sequence: 1, at: at(30)))
    let operationId = try #require(try outboxRows(f).first?.id)

    try f.store.acknowledgeSync(operationId: operationId, sessionId: sessionId)

    let acknowledged = try #require(try session(f, sessionId))
    #expect(acknowledged.acknowledgedActivityAt == at(30))
    #expect(PlaybackSessionStore.hasUnacknowledgedActivity(acknowledged) == false)
  }

  // MARK: - Tail conversion guard

  @Test func aTailIsNotConvertedWhileOneOfItsSyncsIsInFlight() async throws {
    let f = try await makeFixture()
    let sessionId = try onlineSession(f)
    _ = try f.store.recordTick(sessionId: sessionId, tick: tick(position: 30, delta: 15, sequence: 1, at: at(30)))
    let operationId = try #require(try outboxRows(f).first?.id)
    _ = try await f.outbox.transitionAsync(operationId: operationId, to: .sending)

    #expect(try await f.store.convertStaleSessionTail(sessionId: sessionId) == false)
    #expect(try outboxRows(f).map(\.operationKind) == [OutboxOperationKind.sessionSync.rawValue])
  }

  // MARK: - Pending claim time

  @Test func thePendingClaimTimeIsTheNewestUnacknowledgedWrite() async throws {
    let f = try await makeFixture()
    let identity = MediaProgressIdentity.item(itemId: f.itemId)
    #expect(try f.dao.pendingAudioReachedAt(accountId: f.accountId, identity: identity) == nil)

    _ = try f.outbox.enqueueProgress(
      accountId: f.accountId, entityKey: "item-1", podcastEpisodeId: nil,
      coalescingKey: OutboxStore.sessionlessProgressCoalescingKey, localSequence: 1,
      payload: OutboxProgressPayload(currentTime: 10, isFinished: nil, accumulatedDeltaSeconds: 0, reachedAt: at(30)))
    #expect(try f.dao.pendingAudioReachedAt(accountId: f.accountId, identity: identity) == at(30))

    let offline = try #require(
      try f.store.startSession(
        accountId: f.accountId, clientSessionId: "offline-1", itemId: f.itemId, startedAt: at(40), isOffline: true
      ).id)
    _ = try f.store.recordLocalTick(sessionId: offline, tick: tick(position: 60, delta: 20, sequence: 2, at: at(90)))
    #expect(
      try f.dao.pendingAudioReachedAt(accountId: f.accountId, identity: identity) == at(90),
      "an open local session the server has not seen is a claim too")
  }

  /// Play was pressed and the app died before anything was saved. The sitting stays open, and its
  /// start is later than a finish on another device that this one has not pulled yet.
  @Test func anOpenLocalSessionClaimsNothingUntilItHasActivity() async throws {
    let f = try await makeFixture()
    let identity = MediaProgressIdentity.item(itemId: f.itemId)
    let sessionId = try #require(
      try f.store.startSession(
        accountId: f.accountId, clientSessionId: "offline-1", itemId: f.itemId, startedAt: at(40), isOffline: true
      ).id)
    #expect(try f.store.hasActiveOfflineSession(accountId: f.accountId, itemId: f.itemId) == false)
    #expect(try await f.store.hasActiveOfflineSessionAsync(accountId: f.accountId, itemId: f.itemId) == false)
    #expect(try await f.dao.hasPendingStartWrite(accountId: f.accountId, identity: identity) == false)
    #expect(try f.dao.pendingAudioReachedAt(accountId: f.accountId, identity: identity) == nil)

    // A seek adds no listening, and is still a place the server has not seen.
    _ = try f.store.recordLocalTick(sessionId: sessionId, tick: tick(position: 60, delta: 0, sequence: 1, at: at(50)))
    #expect(try f.store.hasActiveOfflineSession(accountId: f.accountId, itemId: f.itemId))
    #expect(try await f.dao.hasPendingStartWrite(accountId: f.accountId, identity: identity))
    #expect(try f.dao.pendingAudioReachedAt(accountId: f.accountId, identity: identity) == at(50))
  }

  @Test func anExplicitWriteMakesThePendingClaimTimeUnknown() async throws {
    let f = try await makeFixture()
    let identity = MediaProgressIdentity.item(itemId: f.itemId)
    _ = try f.outbox.enqueueProgress(
      accountId: f.accountId, entityKey: "item-1", podcastEpisodeId: nil,
      coalescingKey: OutboxStore.explicitCoalescingKeyPrefix + "markFinished", localSequence: 1,
      payload: OutboxProgressPayload(currentTime: 10, isFinished: true, accumulatedDeltaSeconds: 0, reachedAt: at(30)))

    #expect(
      try f.dao.pendingAudioReachedAt(accountId: f.accountId, identity: identity) == nil,
      "a deliberate action keeps winning until the server has it")
  }
}
