import Foundation
import GRDB
import Persistence
import TestSupport
import Testing

@testable import ABSApi
@testable import Persistence
@testable import SyncEngine

/// Queued writes that must not overwrite newer server state, driven through the production
/// enqueue APIs and `OutboxDrainer`: a stale ebook position, and session positions queued before
/// a reset.
@Suite(.timeLimit(.minutes(1))) struct OutboxAuditTests {

  private static let syncPath = "/api/session/server-session-1/sync"
  private let ok = HTTPResponse(statusCode: 200, headers: [:], body: Data())

  // MARK: - F3: a stale ebook position never overwrites newer server ebook progress

  private static let progressPath = "/api/me/progress/item_fixture"

  private func serverEbookRow(ebookProgress: Double, lastUpdate: Date) -> HTTPResponse {
    let row: [String: Any] = [
      "id": "progress_fixture", "libraryItemId": "item_fixture", "currentTime": 0,
      "isFinished": false, "ebookProgress": ebookProgress,
      "lastUpdate": Int64(lastUpdate.timeIntervalSince1970 * 1_000),
    ]
    return HTTPResponse(
      statusCode: 200, headers: ["Content-Type": "application/json"],
      body: try! JSONSerialization.data(withJSONObject: row))
  }

  @Test func aStaleEbookPositionNeverOverwritesNewerServerEbookProgress() async throws {
    let h = try await LocalSessionUploadHarness()
    let written = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded())
    _ = try await MediaProgressDAO(database: h.database).writeEbookPositionAndEnqueueAsync(
      accountId: h.accountId, identity: .item(itemId: h.itemRowId), entityKey: "item_fixture",
      readingPositionJSON: "{\"href\":\"Text/chapter.xhtml\"}", ebookProgress: 0.3, ebookLocation: nil,
      originKey: "device-uuid", now: written)
    // Another device read on to 80% an hour after this write. Answers are per path in order, so a
    // preflight GET takes the row; an unconditional PATCH takes it as its own (200) response.
    await h.http.stub(
      path: Self.progressPath,
      responses: [serverEbookRow(ebookProgress: 0.8, lastUpdate: written.addingTimeInterval(3_600)), ok])

    await h.drainer.drainOutbox(now: written.addingTimeInterval(3 * 86_400))

    let patched = try await h.http.requests(forPath: Self.progressPath)
      .filter { $0.method == .patch }
      .compactMap { try JSONSerialization.jsonObject(with: $0.body ?? Data()) as? [String: Any] }
      .compactMap { $0["ebookProgress"] as? Double }
    #expect(patched.contains(0.3) == false, "a 3-day-old 0.3 must not rewind the server's newer 0.8: \(patched)")
  }

  // MARK: - F5: an ambiguous `/sync` is reconciled before any later resend

  private static let sessionPath = "/api/session/server-session-1"
  private static let firstPass = Date(timeIntervalSince1970: 1_700_000_020)

  /// A session whose first `/sync` (15s) landed on the server but whose answer was lost, and whose
  /// reconciliation read also failed, so the row is left for a later pass.
  private func landedButInconclusive() async throws -> (SessionDrainHarness, Int64) {
    let harness = try await SessionDrainHarness()
    let sessionId = try harness.seedActiveSession(duration: 3600)
    _ = try harness.sessionStore.recordTick(
      sessionId: sessionId,
      tick: PlaybackTick(
        globalPosition: 120, isFinished: false, deltaSecondsSinceLastTick: 15, localSequence: 1,
        originKey: "device-uuid", segmentKey: "seg-1", now: Date(timeIntervalSince1970: 1_700_000_010)))
    // Additive, transport failure on the answer, and the ledger GET left unstubbed so it fails too.
    await harness.http.makeSyncAdditive(path: Self.syncPath)
    await harness.drainer.drainOutbox(now: Self.firstPass, randomUnit: { 1 })
    #expect(await harness.http.serverTimeListening == 15, "the first /sync landed")
    #expect(try harness.sessionRows(sessionId).first?.state == .pending, "left for a later pass")
    return (harness, sessionId)
  }

  @Test func repeatedLedgerFailuresNeverReplayTheAttempt() async throws {
    let (h, session) = try await landedButInconclusive()
    for _ in 0..<3 { await h.drainer.drainOutbox(now: Self.firstPass) }
    #expect(await h.http.requestCount(forPath: Self.syncPath) == 1)
    #expect(await h.http.requestCount(forPath: Self.sessionPath) == 2, "backs off instead of reading every pass")
    let row = try #require(try h.sessionRows(session).first)
    #expect(row.state == .retryWaiting)
    #expect(row.unverifiedSyncDelta == 15, "the evidence waits with it")
    #expect(try h.sessionStore.fetchSession(id: session)?.listenedDeltaSeconds == 15)
  }

  @Test func aSessionReapedAfterALostReplyTakesTheSessionGonePath() async throws {
    let (h, session) = try await landedButInconclusive()
    let notFound = HTTPResponse(statusCode: 404, headers: [:], body: Data())
    await h.http.stub(path: Self.sessionPath, responses: [notFound])
    await h.http.stub(path: Self.syncPath, responses: [notFound])

    await h.drainer.drainOutbox(now: Self.firstPass, randomUnit: { 1 })

    #expect(await h.http.requestCount(forPath: Self.syncPath) == 2, "a gone session cannot double-count")
    #expect(try h.sessionRows(session).isEmpty, "the session-gone path removed its rows")
  }

  @Test func aLegacyRowThatCannotBeReplacedStillDrains() async throws {
    let (h, session) = try await landedButInconclusive()
    // A pre-v126 row has no sequence, and a parked sibling stops the replacement upload.
    try await h.database.writeAsync { db in
      try db.execute(sql: "UPDATE outboxOperation SET unverifiedSyncSequence = NULL")
      var parked = try #require(try OutboxOperationRecord.fetchOne(db))
      parked.id = nil
      parked.clientOperationId = UUID().uuidString
      parked.coalescingKey += ":parked"
      parked.state = .deadLetter
      try parked.insert(db)
    }
    await h.http.serveSessionLedger(path: Self.sessionPath, sessionID: "server-session-1")
    await h.http.stub(path: Self.syncPath, responses: [ok])

    await h.drainer.drainOutbox(now: Self.firstPass, randomUnit: { 1 })

    #expect(await h.http.serverTimeListening == 15, "the landed delta is not replayed")
    #expect(try h.sessionRows(session).allSatisfy { $0.state == .deadLetter }, "the live row drained")
    #expect(try h.sessionStore.fetchSession(id: session)?.acknowledgedListenedSeconds == 15)
  }

  @Test func aGatewayTimeoutIsReconciledLikeALostReply() async throws {
    let h = try await SessionDrainHarness()
    let session = try h.seedActiveSession(duration: 3600)
    _ = try h.sessionStore.recordTick(
      sessionId: session,
      tick: PlaybackTick(
        globalPosition: 120, isFinished: false, deltaSecondsSinceLastTick: 15, localSequence: 1,
        originKey: "device-uuid", segmentKey: "seg-1", now: Date(timeIntervalSince1970: 1_700_000_010)))
    // A proxy timed out after the server had already added the delta.
    await h.http.makeSyncAdditive(path: Self.syncPath)
    await h.http.stub(path: Self.syncPath, responses: [HTTPResponse(statusCode: 504, headers: [:], body: Data())])
    await h.drainer.drainOutbox(now: Self.firstPass, randomUnit: { 0 })
    #expect(try h.sessionRows(session).first?.unverifiedSyncDelta == 15)

    await h.http.serveSessionLedger(path: Self.sessionPath, sessionID: "server-session-1")
    await h.http.stub(path: Self.syncPath, responses: [ok])
    await h.drainer.drainOutbox(now: Self.firstPass, randomUnit: { 0 })

    #expect(await h.http.serverTimeListening == 15, "the delta must be counted once, not twice")
    #expect(try h.sessionRows(session).isEmpty)
  }

  @Test func anUpgradeWithoutAPrefixUsesReplacementEvenWhileFresh() async throws {
    let (h, session) = try await landedButInconclusive()
    try await h.database.writeAsync { db in
      try db.execute(sql: "UPDATE outboxOperation SET unverifiedSyncSequence = NULL")
    }
    await h.http.stub(path: Self.closePath, responses: [ok])
    await h.http.stub(
      path: LocalSessionUploadHarness.localAllPath, responses: [makeLocalAllResponse([("server-session-1", true)])])
    await h.drainer.drainOutbox(now: Self.firstPass)
    #expect(await h.http.requestCount(forPath: Self.syncPath) == 1)
    #expect(await h.http.requestCount(forPath: LocalSessionUploadHarness.localAllPath) == 1)
    #expect(try h.sessionRows(session).isEmpty)
  }

  @Test func aLaterPassReconcilesAnInconclusiveSyncInsteadOfResendingBlind() async throws {
    let (harness, sessionId) = try await landedButInconclusive()
    await harness.http.serveSessionLedger(path: Self.sessionPath, sessionID: "server-session-1")
    await harness.http.stub(path: Self.syncPath, responses: [ok])

    await harness.drainer.drainOutbox(now: Self.firstPass, randomUnit: { 1 })

    #expect(await harness.http.serverTimeListening == 15, "the delta must be counted once, not twice")
    #expect(try harness.sessionRows(sessionId).isEmpty, "acknowledged by reconciliation")
  }

  @Test func aRowLeftSendingByAKillIsReconciledBeforeAnyResend() async throws {
    let (harness, sessionId) = try await landedButInconclusive()
    // The process died with the request in flight: the row is `sending`, as `attempt` leaves it.
    let rowId = try #require(try harness.sessionRows(sessionId).first?.id)
    _ = try harness.outbox.transition(operationId: rowId, to: .sending)
    // Next launch: a new process opens the database; the first store on it recovers stale rows.
    harness.database.outboxSendingRowsRecovered.withLock { $0 = false }
    let relaunchedStore = try OutboxStore(database: harness.database)
    #expect(try harness.sessionRows(sessionId).first?.state == .pending, "launch recovery")
    let relaunched = OutboxDrainer(
      outboxStore: relaunchedStore, database: harness.database, absClient: harness.client,
      account: harness.account, accountId: harness.accountId)
    await harness.http.serveSessionLedger(path: Self.sessionPath, sessionID: "server-session-1")
    await harness.http.stub(path: Self.syncPath, responses: [ok])

    await relaunched.drainOutbox(now: Self.firstPass, randomUnit: { 1 })

    #expect(await harness.http.serverTimeListening == 15, "the landed delta must not be replayed")
  }

  @Test func aTickCoalescedIntoAnInconclusiveRowNeitherReplaysNorLosesListening() async throws {
    let (harness, sessionId) = try await landedButInconclusive()
    // 4 more seconds of listening arrive in the same segment and coalesce into the pending row.
    _ = try harness.sessionStore.recordTick(
      sessionId: sessionId,
      tick: PlaybackTick(
        globalPosition: 124, isFinished: false, deltaSecondsSinceLastTick: 4, localSequence: 2,
        originKey: "device-uuid", segmentKey: "seg-1", now: Date(timeIntervalSince1970: 1_700_000_014)))
    #expect(try harness.sessionRows(sessionId).count == 1, "coalesced into one row")
    await harness.http.serveSessionLedger(path: Self.sessionPath, sessionID: "server-session-1")
    await harness.http.stub(path: Self.syncPath, responses: [ok, ok])

    await harness.drainer.drainOutbox(now: Self.firstPass, randomUnit: { 1 })

    #expect(await harness.http.serverTimeListening == 19, "15 landed + 4 new = 19 true seconds")
    #expect(try harness.sessionRows(sessionId).isEmpty)
    let session = try #require(try harness.sessionStore.fetchSession(id: sessionId))
    #expect(session.acknowledgedListenedSeconds == 19)
  }

  @Test func resetAlsoClearsAnAlreadyConvertedSessionTail() async throws {
    let h = try await SessionDrainHarness()
    let id = try h.seedActiveSession()
    _ = try h.sessionStore.recordTick(
      sessionId: id,
      tick: PlaybackTick(
        globalPosition: 120, isFinished: false, deltaSecondsSinceLastTick: 15, localSequence: 1,
        originKey: "device", segmentKey: "first", now: Self.tick))
    try #require(try await h.sessionStore.convertStaleSessionTail(sessionId: id))
    try await ItemProgressIntentStore(database: h.database)
      .resetProgressAsync(itemID: SessionDrainHarness.itemID, originKey: "device")
    let tail = try #require(try h.sessionRows(id).first)
    #expect(tail.payloadCurrentTime == 0)
    #expect(tail.payloadAccumulatedDeltaSeconds == 15)
  }

  @Test func staleEbookAcknowledgementKeepsTheStampSent() async throws {
    let h = try await LocalSessionUploadHarness()
    let written = Date(timeIntervalSince1970: 1_700_000_000)
    let dao = MediaProgressDAO(database: h.database)
    _ = try await dao.writeEbookPositionAndEnqueueAsync(
      accountId: h.accountId, identity: .item(itemId: h.itemRowId), entityKey: "item_fixture",
      readingPositionJSON: "{}", ebookProgress: 0.3, ebookLocation: nil, originKey: "device", now: written)
    await h.http.stub(
      path: Self.progressPath,
      responses: [
        serverEbookRow(ebookProgress: 0.1, lastUpdate: written.addingTimeInterval(-100)), ok,
      ])
    await h.drainer.drainOutbox(now: written.addingTimeInterval(3600))
    let row = try #require(try dao.fetchCurrent(accountId: h.accountId, identity: .item(itemId: h.itemRowId)))
    #expect(row.serverUpdatedAt == written)
  }

  // MARK: - H8: a reset's DELETE versus a queued older-position `/sync`

  private static let deletePath = "/api/me/progress/progress_fixture"

  /// A session `/sync` at position 120 is retained by backoff, then the user resets the item. The
  /// reset drains under the item key and finishes (the `/sync` row is not yet due). When the
  /// `/sync` becomes due it is sent, and would write position 120 over the deleted row; the reset
  /// zeroes its position instead. Different keys drain concurrently, so only a `/sync` already
  /// `sending` when the reset is made can still land after the DELETE.
  @Test(arguments: [false, true])
  func queuedSyncRespectsResetAndSubsequentListening(resumed: Bool) async throws {
    let harness = try await SessionDrainHarness()
    let sessionId = try harness.seedActiveSession(duration: 3600)
    _ = try harness.sessionStore.recordTick(
      sessionId: sessionId,
      tick: PlaybackTick(
        globalPosition: 120, isFinished: false, deltaSecondsSinceLastTick: 15, localSequence: 1,
        originKey: "device-uuid", segmentKey: "seg-1", now: Date(timeIntervalSince1970: 1_700_000_010)))
    await harness.http.stub(
      path: Self.syncPath, responses: [HTTPResponse(statusCode: 503, headers: [:], body: Data())])
    let first = SessionDrainHarness.liveNow
    await harness.drainer.drainOutbox(now: first, randomUnit: { 1 })
    #expect(try harness.sessionRows(sessionId).first?.state == .retryWaiting)

    try await ItemProgressIntentStore(database: harness.database)
      .resetProgressAsync(itemID: SessionDrainHarness.itemID, originKey: "device-uuid")
    let serverRow: [String: Any] = [
      "id": "progress_fixture", "libraryItemId": SessionDrainHarness.itemID, "currentTime": 120,
      "isFinished": false, "lastUpdate": Int64(first.timeIntervalSince1970 * 1_000),
    ]
    await harness.http.stub(
      path: "/api/me/progress/\(SessionDrainHarness.itemID)",
      responses: [
        HTTPResponse(
          statusCode: 200, headers: ["Content-Type": "application/json"],
          body: try JSONSerialization.data(withJSONObject: serverRow)),
        // Confirms the DELETE. Without it the reset stays unsent and withholds resumed listening.
        HTTPResponse(statusCode: 404, headers: [:], body: Data()),
      ])
    await harness.http.stub(path: Self.deletePath, responses: [ok])
    await harness.http.stub(path: Self.syncPath, responses: [ok])

    // Before the sync's backoff elapses only the reset can run; then the sync becomes due.
    await harness.drainer.drainOutbox(now: first, randomUnit: { 1 })
    if resumed {
      _ = try harness.sessionStore.recordNextTick(
        sessionId: sessionId,
        tick: PlaybackTick(
          globalPosition: 42, isFinished: false, deltaSecondsSinceLastTick: 4, localSequence: 3,
          originKey: "device-uuid", segmentKey: "after", now: first))
      await harness.http.stub(path: Self.syncPath, responses: [ok, ok])
    }
    await harness.drainer.drainOutbox(now: first.addingTimeInterval(BackoffPolicy.baseDelay), randomUnit: { 1 })

    let requests = await harness.http.requests
    let deleteIndex = try #require(
      requests.firstIndex { $0.method == .delete && $0.url.path == Self.deletePath }, "reset DELETE sent")
    let syncsAfterDelete = try requests[(deleteIndex + 1)...]
      .filter { $0.url.path == Self.syncPath }
      .map { try #require(JSONSerialization.jsonObject(with: $0.body ?? Data()) as? [String: Any]) }
    #expect(syncsAfterDelete.isEmpty == false, "the queued /sync still goes out, carrying its listening")
    for body in syncsAfterDelete {
      #expect(body["currentTime"] as? Double == (resumed ? 42 : 0))
    }
    #expect(syncsAfterDelete.compactMap { $0["timeListened"] as? Double }.reduce(0, +) == (resumed ? 19 : 15))
  }

  // MARK: - Reset zeroes every pre-reset session position

  private static let resetItemPath = "/api/me/progress/\(SessionDrainHarness.itemID)"
  private static let closePath = "/api/session/server-session-1/close"
  private static let tick = Date(timeIntervalSince1970: 1_700_000_010)

  private func jsonBodies(_ requests: [HTTPRequest]) throws -> [[String: Any]] {
    try requests.map { try #require(JSONSerialization.jsonObject(with: $0.body ?? Data()) as? [String: Any]) }
  }

  @Test func aQueuedCloseAfterAResetCarriesPositionZeroAndItsListening() async throws {
    let harness = try await SessionDrainHarness()
    let sessionId = try harness.seedActiveSession(duration: 3600)
    _ = try harness.sessionStore.recordTick(
      sessionId: sessionId,
      tick: PlaybackTick(
        globalPosition: 120, isFinished: false, deltaSecondsSinceLastTick: 15, localSequence: 1,
        originKey: "device-uuid", segmentKey: "seg-1", now: Self.tick))
    _ = try harness.sessionStore.close(
      sessionId: sessionId,
      tick: PlaybackSessionClose(
        globalPosition: 120, deltaSecondsSinceLastSend: 5, localSequence: 2, now: Self.tick))
    try await ItemProgressIntentStore(database: harness.database)
      .resetProgressAsync(itemID: SessionDrainHarness.itemID, originKey: "device-uuid")
    let serverRow: [String: Any] = [
      "id": "progress_fixture", "libraryItemId": SessionDrainHarness.itemID, "currentTime": 120,
      "isFinished": false, "lastUpdate": Int64(SessionDrainHarness.liveNow.timeIntervalSince1970 * 1_000),
    ]
    await harness.http.stub(
      path: Self.resetItemPath,
      responses: [
        HTTPResponse(
          statusCode: 200, headers: ["Content-Type": "application/json"],
          body: try JSONSerialization.data(withJSONObject: serverRow))
      ])
    await harness.http.stub(path: Self.deletePath, responses: [ok])
    await harness.http.stub(path: Self.syncPath, responses: [ok])
    await harness.http.stub(path: Self.closePath, responses: [ok])

    await harness.drainer.drainOutbox(now: SessionDrainHarness.liveNow)

    let closes = try jsonBodies(await harness.http.requests(forPath: Self.closePath))
    #expect(closes.count == 1)
    #expect(closes.first?["currentTime"] as? Double == 0, "the close must not restore position 120")
    #expect(closes.first?["timeListened"] as? Double == 5, "the listening is kept")
    let syncs = try jsonBodies(await harness.http.requests(forPath: Self.syncPath))
    #expect(syncs.allSatisfy { $0["currentTime"] as? Double == 0 })
  }

  /// The upload body of the one local session, read from its `local-all` request.
  private func uploadedSession(_ h: LocalSessionUploadHarness) async throws -> [String: Any] {
    let requests = await h.http.requests(forPath: LocalSessionUploadHarness.localAllPath)
    let body = try #require(try jsonBodies(requests).first)
    let sessions = try #require(body["sessions"] as? [[String: Any]])
    return try #require(sessions.first)
  }

  private func startOfflineSession(_ h: LocalSessionUploadHarness, id: String) throws -> Int64 {
    let started = try h.sessionStore.startSession(
      accountId: h.accountId, clientSessionId: id, itemId: h.itemRowId, duration: 3600,
      startedAt: Self.tick, isOffline: true)
    let sessionId = try #require(started.id)
    _ = try h.sessionStore.recordLocalTick(
      sessionId: sessionId,
      tick: PlaybackTick(
        globalPosition: 120, isFinished: false, deltaSecondsSinceLastTick: 15, localSequence: 1,
        originKey: "device-uuid", segmentKey: "seg-1", now: Self.tick))
    return sessionId
  }

  @Test func aClosedUnsentLocalUploadAfterAResetCarriesPositionZeroAndItsListening() async throws {
    let h = try await LocalSessionUploadHarness()
    let clientId = UUID().uuidString
    let sessionId = try startOfflineSession(h, id: clientId)
    _ = try h.sessionStore.closeLocalSession(
      sessionId: sessionId,
      tick: PlaybackSessionClose(
        globalPosition: 120, deltaSecondsSinceLastSend: 5, localSequence: 2, now: Self.tick))
    try await ItemProgressIntentStore(database: h.database)
      .resetProgressAsync(itemID: "item_fixture", originKey: "device-uuid")
    await h.http.stub(
      path: LocalSessionUploadHarness.localAllPath, responses: [makeLocalAllResponse([(clientId, true)])])

    await h.drainer.drainLocalSessionUploads(now: Self.tick.addingTimeInterval(30))

    let uploaded = try await uploadedSession(h)
    #expect(uploaded["currentTime"] as? Double == 0, "the upload must not restore position 120")
    #expect(uploaded["timeListening"] as? Double == 20, "15 + 5 seconds listened, unchanged")
  }

  @Test func aPausedLocalSessionThatIsResetThenClosedUploadsZeroNotItsOldPosition() async throws {
    let h = try await LocalSessionUploadHarness()
    let clientId = UUID().uuidString
    let sessionId = try startOfflineSession(h, id: clientId)
    try await ItemProgressIntentStore(database: h.database)
      .resetProgressAsync(itemID: "item_fixture", originKey: "device-uuid")
    // The coordinator closes the active session from the record's own position, as production does.
    let session = try #require(try h.sessionStore.fetchSession(id: sessionId))
    _ = try h.sessionStore.closeLocalSession(
      sessionId: sessionId,
      tick: PlaybackSessionClose(
        globalPosition: session.globalPosition, deltaSecondsSinceLastSend: 0, localSequence: 2,
        now: Self.tick))
    await h.http.stub(
      path: LocalSessionUploadHarness.localAllPath, responses: [makeLocalAllResponse([(clientId, true)])])

    await h.drainer.drainLocalSessionUploads(now: Self.tick.addingTimeInterval(30))

    let uploaded = try await uploadedSession(h)
    #expect(uploaded["currentTime"] as? Double == 0, "closed from the reset record, not the old 120")
    #expect(uploaded["timeListening"] as? Double == 15)
  }
}
