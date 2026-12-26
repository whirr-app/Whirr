import Foundation
import GRDB
import Persistence
import TestSupport
import Testing

@testable import ABSApi
@testable import SyncEngine

/// A streamed session that lost its network (PSW.11): its queued `/sync` rows would each
/// overwrite the server's progress on arrival, so once its last activity is stale they become one
/// `sessionTailUpload` row that closes the session without a body and uploads it through
/// newer-wins `local-all`. Also the activity-only close of PSW.9.
@Suite struct SessionTailDrainTests {
  private static let syncPath = "/api/session/server-session-1/sync"
  private static let closePath = "/api/session/server-session-1/close"
  private static let localAllPath = "/api/session/local-all"
  private static let listenedAt = Date(timeIntervalSince1970: 1_700_000_600)
  /// An hour after the last listen: the network came back long after.
  private static let reconnectedAt = listenedAt.addingTimeInterval(3_600)

  private let ok = HTTPResponse(statusCode: 200, headers: [:], body: Data())

  private func localAllAccepted(progressSynced: Bool = true) -> HTTPResponse {
    let row: [String: Any] = ["id": "server-session-1", "success": true, "progressSynced": progressSynced]
    return HTTPResponse(
      statusCode: 200, headers: ["Content-Type": "application/json"],
      body: try! JSONSerialization.data(withJSONObject: ["results": [row]]))
  }

  private func tick(
    _ h: SessionDrainHarness, sessionId: Int64, position: Double, delta: Double, sequence: Int64, at now: Date
  ) throws {
    _ = try h.sessionStore.recordTick(
      sessionId: sessionId,
      tick: PlaybackTick(
        globalPosition: position, isFinished: false, deltaSecondsSinceLastTick: delta,
        localSequence: sequence, originKey: "device-uuid", segmentKey: "seg-1", now: now))
  }

  private func session(_ h: SessionDrainHarness, _ id: Int64) throws -> PlaybackSessionRecord? {
    try h.database.read { db in try PlaybackSessionRecord.fetchOne(db, key: id) }
  }

  private func uploaded(_ h: SessionDrainHarness) async throws -> [String: Any] {
    let request = try #require(await h.http.requests(forPath: Self.localAllPath).first)
    let body = try #require(JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any])
    return try #require((body["sessions"] as? [[String: Any]])?.first)
  }

  // MARK: - Fresh rows

  @Test func aFreshSyncRowSendsAsBefore() async throws {
    let h = try await SessionDrainHarness()
    let sessionId = try h.seedActiveSession()
    try tick(h, sessionId: sessionId, position: 120, delta: 15, sequence: 1, at: Self.listenedAt)
    await h.http.stub(path: Self.syncPath, responses: [ok])

    await h.drainer.drainOutbox(now: Self.listenedAt.addingTimeInterval(30))

    #expect(await h.http.requestCount(forPath: Self.syncPath) == 1)
    #expect(await h.http.requestCount(forPath: Self.localAllPath) == 0)
    #expect(try session(h, sessionId)?.state == .active)
  }

  // MARK: - Stale tail

  @Test func aStaleTailClosesWithoutABodyThenUploadsTheWholeSessionUnderTheServersId() async throws {
    let h = try await SessionDrainHarness()
    let sessionId = try h.seedActiveSession()
    try tick(
      h, sessionId: sessionId, position: 100, delta: 20, sequence: 1, at: Self.listenedAt.addingTimeInterval(-60))
    let first = try #require(try h.sessionRows(sessionId).first?.id)
    try h.sessionStore.acknowledgeSync(operationId: first, sessionId: sessionId)
    try tick(h, sessionId: sessionId, position: 120, delta: 15, sequence: 2, at: Self.listenedAt)
    await h.http.stub(path: Self.closePath, responses: [ok])
    await h.http.stub(path: Self.localAllPath, responses: [localAllAccepted()])

    await h.drainer.drainOutbox(now: Self.reconnectedAt)

    #expect(await h.http.requestCount(forPath: Self.syncPath) == 0, "a stale /sync would overwrite on arrival")
    let close = try #require(await h.http.requests(forPath: Self.closePath).first)
    #expect(close.body == nil || close.body?.isEmpty == true, "a body-less close writes no progress")
    let upload = try await uploaded(h)
    #expect(upload["id"] as? String == "server-session-1")
    #expect(upload["currentTime"] as? Double == 120)
    #expect(
      upload["timeListening"] as? Double == 35,
      "acknowledged plus unacknowledged: local-all replaces the session's figure rather than adding")
    #expect(
      upload["updatedAt"] as? Double == Self.listenedAt.timeIntervalSince1970 * 1_000,
      "stamped with the last listen, so newer progress elsewhere wins")
    #expect(upload["startTime"] == nil)
    #expect(try session(h, sessionId) == nil)
    #expect(try h.sessionRows(sessionId).isEmpty)
    #expect(await h.recovery.calls.map { $0.itemID } == [SessionDrainHarness.itemID])
  }

  @Test func aTailWhoseUploadFailedResumesAtTheUploadWithoutClosingAgain() async throws {
    let h = try await SessionDrainHarness()
    let sessionId = try h.seedActiveSession()
    try tick(h, sessionId: sessionId, position: 120, delta: 15, sequence: 1, at: Self.listenedAt)
    await h.http.stub(path: Self.closePath, responses: [ok])
    await h.http.stub(path: Self.localAllPath, responses: [HTTPResponse(statusCode: 503, headers: [:], body: Data())])

    await h.drainer.drainOutbox(now: Self.reconnectedAt, randomUnit: { 0 })

    let tail = try #require(try h.sessionRows(sessionId).first)
    #expect(tail.operationKind == OutboxOperationKind.sessionTailUpload.rawValue)
    #expect(tail.sessionTailPhase == .upload)
    #expect(try session(h, sessionId)?.state == .active, "a failed upload never reaches session-gone")
    #expect(await h.recovery.calls.isEmpty)

    await h.http.stub(path: Self.localAllPath, responses: [localAllAccepted()])
    await h.drainer.drainOutbox(now: Self.reconnectedAt.addingTimeInterval(86_400))

    #expect(await h.http.requestCount(forPath: Self.closePath) == 1)
    #expect(await h.http.requestCount(forPath: Self.localAllPath) == 2)
    #expect(try session(h, sessionId) == nil)
  }

  @Test func aCloseTheServerNoLongerKnowsStillUploads() async throws {
    let h = try await SessionDrainHarness()
    let sessionId = try h.seedActiveSession()
    try tick(h, sessionId: sessionId, position: 120, delta: 15, sequence: 1, at: Self.listenedAt)
    await h.http.stub(path: Self.closePath, responses: [HTTPResponse(statusCode: 404, headers: [:], body: Data())])
    await h.http.stub(path: Self.localAllPath, responses: [localAllAccepted()])

    await h.drainer.drainOutbox(now: Self.reconnectedAt)

    #expect(await h.http.requestCount(forPath: Self.localAllPath) == 1)
    #expect(try session(h, sessionId) == nil)
    #expect(
      try h.database.read { db in try OutboxOperationRecord.fetchCount(db) } == 0,
      "no session-gone position row: the upload recorded the tail")
  }

  @Test func aTransportFailureOnTheCloseRetriesTheTailNotSessionGone() async throws {
    let h = try await SessionDrainHarness()
    let sessionId = try h.seedActiveSession()
    try tick(h, sessionId: sessionId, position: 120, delta: 15, sequence: 1, at: Self.listenedAt)

    await h.drainer.drainOutbox(now: Self.reconnectedAt, randomUnit: { 0 })

    let tail = try #require(try h.sessionRows(sessionId).first)
    #expect(tail.operationKind == OutboxOperationKind.sessionTailUpload.rawValue)
    #expect(tail.state == .retryWaiting)
    #expect(tail.sessionTailPhase == .close)
    #expect(try session(h, sessionId)?.state == .active)
    #expect(await h.recovery.calls.isEmpty)
  }

  @Test func aSessionWithoutAServerIdKeepsTodaysPath() async throws {
    let h = try await SessionDrainHarness()
    let sessionId = try h.seedActiveSession(serverSessionId: nil)
    try tick(h, sessionId: sessionId, position: 120, delta: 15, sequence: 1, at: Self.listenedAt)

    await h.drainer.drainOutbox(now: Self.reconnectedAt)

    let rows = try h.sessionRows(sessionId)
    #expect(rows.map(\.operationKind) == [OutboxOperationKind.sessionSync.rawValue])
    #expect(await h.http.requestCount(forPath: Self.localAllPath) == 0)
  }

  // MARK: - Listening resumed while a tail waits

  /// Converts the first listen to a tail whose upload fails, then resumes on the same session.
  private func resumeBehindAFailedTail(_ h: SessionDrainHarness) async throws -> Int64 {
    let sessionId = try h.seedActiveSession()
    try tick(h, sessionId: sessionId, position: 120, delta: 15, sequence: 1, at: Self.listenedAt)
    await h.http.stub(path: Self.closePath, responses: [ok])
    await h.http.stub(path: Self.localAllPath, responses: [HTTPResponse(statusCode: 503, headers: [:], body: Data())])
    await h.drainer.drainOutbox(now: Self.reconnectedAt, randomUnit: { 0 })
    try tick(h, sessionId: sessionId, position: 130, delta: 10, sequence: 2, at: Self.resumedAt)
    return sessionId
  }

  private static let resumedAt = reconnectedAt.addingTimeInterval(1)
  private static let retriedAt = reconnectedAt.addingTimeInterval(60)

  @Test func listeningResumedBeforeTheTailIsAcceptedStillUploads() async throws {
    let h = try await SessionDrainHarness()
    let sessionId = try await resumeBehindAFailedTail(h)
    await h.http.stub(path: Self.localAllPath, responses: [localAllAccepted(), localAllAccepted()])

    await h.drainer.drainOutbox(now: Self.retriedAt)

    let last = try await lastUpload(h)
    #expect(last["timeListening"] as? Double == 25, "local-all replaces, so the final total is the whole session")
    #expect(last["currentTime"] as? Double == 130)
    #expect(last["updatedAt"] as? Double == Self.resumedAt.timeIntervalSince1970 * 1_000)
    #expect(await h.http.requestCount(forPath: Self.syncPath) == 0, "the server session is already closed")
    #expect(try session(h, sessionId) == nil)
    #expect(try h.sessionRows(sessionId).isEmpty)
  }

  /// With no progress row, the first upload creates one stamped on arrival, and the server then
  /// refuses anything reached earlier. So the newest place has to be in the first upload.
  @Test func aWaitingTailIsSentWithTheListeningResumedSince() async throws {
    let h = try await SessionDrainHarness()
    let sessionId = try await resumeBehindAFailedTail(h)
    await h.http.stub(
      path: Self.localAllPath, responses: [localAllAccepted(), localAllAccepted(progressSynced: false)])

    await h.drainer.drainOutbox(now: Self.retriedAt)

    let sent = try await uploads(h)
    #expect(sent.count == 2, "the one that failed, then the whole session once")
    #expect(sent[1]["currentTime"] as? Double == 130)
    #expect(sent[1]["updatedAt"] as? Double == Self.resumedAt.timeIntervalSince1970 * 1_000)
    #expect(sent[1]["timeListening"] as? Double == 25)
    #expect(try session(h, sessionId) == nil)
  }

  /// A failed send keeps everything it caught up on: the `/sync` rows it replaced are gone.
  @Test func aCaughtUpTailThatFailsAgainStillCarriesEverything() async throws {
    let h = try await SessionDrainHarness()
    let sessionId = try await resumeBehindAFailedTail(h)
    await h.http.stub(path: Self.localAllPath, responses: [HTTPResponse(statusCode: 503, headers: [:], body: Data())])

    await h.drainer.drainOutbox(now: Self.retriedAt, randomUnit: { 0 })

    let rows = try h.sessionRows(sessionId)
    #expect(rows.map(\.operationKind) == [OutboxOperationKind.sessionTailUpload.rawValue])
    #expect(rows.first?.payloadCurrentTime == 130)
    #expect(rows.first?.payloadAccumulatedDeltaSeconds == 25)
    #expect(rows.first?.reachedAt == Self.resumedAt)
  }

  /// Listening resumed while the upload is on the wire cannot join it, so it needs a second one.
  @Test func aFailedFollowUpUploadKeepsTheResumedListeningAndFreesTheSlot() async throws {
    let h = try await SessionDrainHarness()
    let sessionId = try h.seedActiveSession()
    try tick(h, sessionId: sessionId, position: 120, delta: 15, sequence: 1, at: Self.listenedAt)
    await h.http.stub(path: Self.closePath, responses: [ok])
    await h.http.hang(path: Self.localAllPath)
    async let drain: Void = h.drainer.drainOutbox(now: Self.reconnectedAt, randomUnit: { 0 })
    await h.http.waitUntilRequested(path: Self.localAllPath)
    try tick(h, sessionId: sessionId, position: 130, delta: 10, sequence: 2, at: Self.resumedAt)
    await h.http.stub(path: Self.localAllPath, responses: [HTTPResponse(statusCode: 503, headers: [:], body: Data())])
    await h.http.release(path: Self.localAllPath, with: localAllAccepted())
    await drain

    let tail = try #require(try h.sessionRows(sessionId).first)
    #expect(try h.sessionRows(sessionId).count == 1)
    #expect(tail.operationKind == OutboxOperationKind.sessionTailUpload.rawValue)
    #expect(tail.sessionTailPhase == .upload, "never closes the server session twice")
    #expect(tail.payloadAccumulatedDeltaSeconds == 25)
    #expect(
      try session(h, sessionId)?.state == .closedAwaitingUpload,
      "the replacement session the player is offered needs the active slot")
    #expect(await h.recovery.calls.map { $0.itemID } == [SessionDrainHarness.itemID])
  }

  /// The server kept something newer than the first listen. The resumed listen is newer still, so
  /// its own upload decides, and its finish must not be discarded as superseded.
  @Test func aSupersededTailDoesNotDiscardAFinishReachedAfterResuming() async throws {
    let h = try await SessionDrainHarness()
    let sessionId = try await resumeBehindAFailedTail(h)
    _ = try h.sessionStore.recordTick(
      sessionId: sessionId,
      tick: PlaybackTick(
        globalPosition: 3_600, isFinished: true, deltaSecondsSinceLastTick: 5, localSequence: 3,
        originKey: "device-uuid", segmentKey: "seg-1", now: Self.resumedAt.addingTimeInterval(5)))
    let tail = try #require(
      try h.sessionRows(sessionId).first { $0.operationKind == OutboxOperationKind.sessionTailUpload.rawValue }?.id)

    _ = try await h.sessionStore.acknowledgeSessionTail(
      operationId: tail, sessionId: sessionId, progressNotSynced: true)

    let rows = try h.database.read { db in try OutboxOperationRecord.fetchAll(db) }
    #expect(rows.contains { $0.payloadIsFinished == true })
    #expect(try h.sessionRows(sessionId).map(\.payloadAccumulatedDeltaSeconds) == [30])
  }

  /// The refused tail speaks only for its own time. A later sitting's finish is newer than it.
  @Test func aSupersededTailKeepsAFinishFromALaterSitting() async throws {
    let h = try await SessionDrainHarness()
    let sessionId = try h.seedActiveSession()
    try tick(h, sessionId: sessionId, position: 120, delta: 15, sequence: 1, at: Self.listenedAt)
    _ = try await h.sessionStore.convertStaleSessionTail(sessionId: sessionId)
    let tail = try #require(try h.sessionRows(sessionId).first?.id)
    for (segment, offset) in [("before", -10.0), ("after", 10.0)] {
      _ = try h.outbox.enqueueProgress(
        accountId: h.accountId, entityKey: SessionDrainHarness.itemID, podcastEpisodeId: nil,
        coalescingKey: OutboxStore.playbackFinishedCoalescingKeyPrefix + segment, localSequence: 2,
        payload: OutboxProgressPayload(
          currentTime: 3_600, isFinished: true, accumulatedDeltaSeconds: 0,
          reachedAt: Self.listenedAt.addingTimeInterval(offset)))
    }

    _ = try await h.sessionStore.acknowledgeSessionTail(
      operationId: tail, sessionId: sessionId, progressNotSynced: true)

    let rows = try h.database.read { db in try OutboxOperationRecord.fetchAll(db) }
    #expect(rows.map(\.coalescingKey) == [OutboxStore.playbackFinishedCoalescingKeyPrefix + "after"])
  }

  /// The launch probe's 404 is expected after the tail's close, and the tail it keeps must carry
  /// everything heard since the tail was frozen.
  @Test func aRelaunchKeepsListeningResumedBehindTheTail() async throws {
    let h = try await SessionDrainHarness()
    let sessionId = try await resumeBehindAFailedTail(h)

    _ = try h.sessionStore.markSessionGone(sessionId: sessionId, now: Self.retriedAt)
    await h.http.stub(path: Self.localAllPath, responses: [localAllAccepted(), localAllAccepted()])
    await h.drainer.drainOutbox(now: Self.retriedAt)

    let last = try await lastUpload(h)
    #expect(last["timeListening"] as? Double == 25)
    #expect(last["currentTime"] as? Double == 130)
    #expect(try session(h, sessionId) == nil)
  }

  private func lastUpload(_ h: SessionDrainHarness) async throws -> [String: Any] {
    try #require(try await uploads(h).last)
  }

  private func uploads(_ h: SessionDrainHarness) async throws -> [[String: Any]] {
    try await h.http.requests(forPath: Self.localAllPath).map { request in
      let body = try #require(JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any])
      return try #require((body["sessions"] as? [[String: Any]])?.first)
    }
  }

  // MARK: - Activity-only close (PSW.9)

  @Test func aCloseWithNoUnacknowledgedActivityHasNoBody() async throws {
    let h = try await SessionDrainHarness()
    let sessionId = try h.seedActiveSession()
    try tick(h, sessionId: sessionId, position: 120, delta: 15, sequence: 1, at: Self.listenedAt)
    let first = try #require(try h.sessionRows(sessionId).first?.id)
    try h.sessionStore.acknowledgeSync(operationId: first, sessionId: sessionId)
    _ = try h.sessionStore.close(
      sessionId: sessionId,
      tick: PlaybackSessionClose(
        globalPosition: 120, deltaSecondsSinceLastSend: 0, localSequence: 2,
        now: Self.listenedAt.addingTimeInterval(600)))
    await h.http.stub(path: Self.closePath, responses: [ok])

    await h.drainer.drainOutbox(now: Self.listenedAt.addingTimeInterval(601))

    let close = try #require(await h.http.requests(forPath: Self.closePath).first)
    #expect(
      close.body == nil || close.body?.isEmpty == true,
      "paused, then closed ten minutes later: a body would stamp the server row with the close time")
  }

  @Test func aCloseWithUnsentListeningKeepsItsBody() async throws {
    let h = try await SessionDrainHarness()
    let sessionId = try h.seedActiveSession()
    _ = try h.sessionStore.close(
      sessionId: sessionId,
      tick: PlaybackSessionClose(
        globalPosition: 140, deltaSecondsSinceLastSend: 20, localSequence: 1, now: Self.listenedAt))
    await h.http.stub(path: Self.closePath, responses: [ok])

    await h.drainer.drainOutbox(now: Self.listenedAt.addingTimeInterval(5))

    let close = try #require(await h.http.requests(forPath: Self.closePath).first)
    let body = try #require(JSONSerialization.jsonObject(with: close.body ?? Data()) as? [String: Any])
    #expect(body["currentTime"] as? Double == 140)
  }
}
