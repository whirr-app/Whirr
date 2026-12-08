import Foundation
import GRDB
import Persistence
import TestSupport
import Testing

@testable import ABSApi
@testable import SyncEngine

/// An open local session's position travels as a one-session `local-all` upload (PSW.2), which the
/// server checks newer-wins, instead of a position PATCH, which overwrites. And a `local-all` row
/// with `progressSynced: false` drops this device's superseded claims (PSW.5).
@Suite struct LocalSessionProgressDrainTests {
  private static let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded())

  private func startLocalSession(_ h: LocalSessionUploadHarness, clientSessionId: String) throws -> Int64 {
    try #require(
      try h.sessionStore.startSession(
        accountId: h.accountId, clientSessionId: clientSessionId, itemId: h.itemRowId,
        duration: 6_000, startedAt: Self.now.addingTimeInterval(-60), isOffline: true
      ).id)
  }

  private func tick(
    _ h: LocalSessionUploadHarness, sessionId: Int64, position: Double, delta: Double, sequence: Int64,
    isFinished: Bool = false
  ) throws {
    _ = try h.sessionStore.recordLocalTick(
      sessionId: sessionId,
      tick: PlaybackTick(
        globalPosition: position, isFinished: isFinished, deltaSecondsSinceLastTick: delta,
        localSequence: sequence, originKey: "device-uuid", segmentKey: "seg-\(sequence)", now: Self.now))
  }

  private func localAllResponse(id: String, progressSynced: Any?) -> HTTPResponse {
    var row: [String: Any] = ["id": id, "success": true]
    if let progressSynced { row["progressSynced"] = progressSynced }
    return HTTPResponse(
      statusCode: 200, headers: ["Content-Type": "application/json"],
      body: try! JSONSerialization.data(withJSONObject: ["results": [row]]))
  }

  private func rows(_ h: LocalSessionUploadHarness, kind: OutboxOperationKind) throws -> [OutboxOperationRecord] {
    try h.database.read { db in
      try OutboxOperationRecord.filter(Column("operationKind") == kind.rawValue).fetchAll(db)
    }
  }

  private func uploadedSessions(_ h: LocalSessionUploadHarness) async throws -> [[String: Any]] {
    let request = try #require(await h.http.requests(forPath: LocalSessionUploadHarness.localAllPath).first)
    let body = try #require(JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any])
    return try #require(body["sessions"] as? [[String: Any]])
  }

  // MARK: - In-progress upload

  @Test func anOpenLocalSessionsPositionDrainsAsAOneSessionLocalAllAndTheSessionStaysOpen() async throws {
    let h = try await LocalSessionUploadHarness()
    let sessionId = try startLocalSession(h, clientSessionId: "open-session")
    try tick(h, sessionId: sessionId, position: 30, delta: 30, sequence: 1)
    try tick(h, sessionId: sessionId, position: 45, delta: 15, sequence: 2)
    await h.http.stub(
      path: LocalSessionUploadHarness.localAllPath,
      responses: [localAllResponse(id: "open-session", progressSynced: true)])

    await h.drainer.drainOutbox(now: Self.now)

    let sessions = try await uploadedSessions(h)
    #expect(sessions.count == 1)
    #expect(sessions.first?["id"] as? String == "open-session")
    #expect(sessions.first?["currentTime"] as? Double == 45)
    #expect(
      sessions.first?["timeListening"] as? Double == 45,
      "the session's whole listening: local-all replaces the figure for a repeated id, never adds")
    #expect(try rows(h, kind: .localSessionProgress).isEmpty)
    #expect(try rows(h, kind: .progress).isEmpty, "no position PATCH is ever queued for a local session")
    let session = try h.database.read { db in try PlaybackSessionRecord.fetchOne(db, key: sessionId) }
    #expect(session?.state == .active)
  }

  @Test func theOrdinaryDrainNeverPicksUpAClosedSessionsUploadRow() async throws {
    let h = try await LocalSessionUploadHarness()
    let seeded = try await h.seedClosedLocalSession(clientSessionId: "closed-session")

    await h.drainer.drainOutbox(now: Self.now)

    #expect(await h.http.requestCount(forPath: LocalSessionUploadHarness.localAllPath) == 0)
    #expect(try h.fetchOperation(seeded.operationId)?.state == .pending, "it waits for the batch drain")
  }

  @Test func theBatchDrainSkipsASessionWhoseInProgressUploadIsStillSending() async throws {
    let h = try await LocalSessionUploadHarness()
    let sessionId = try startLocalSession(h, clientSessionId: "racing-session")
    try tick(h, sessionId: sessionId, position: 30, delta: 30, sequence: 1)
    let inProgress = try #require(try rows(h, kind: .localSessionProgress).first?.id)
    _ = try await h.outbox.transitionAsync(operationId: inProgress, to: .sending)
    _ = try h.sessionStore.closeLocalSession(
      sessionId: sessionId,
      tick: PlaybackSessionClose(globalPosition: 40, deltaSecondsSinceLastSend: 10, localSequence: 2, now: Self.now))

    await h.drainer.drainLocalSessionUploads()

    #expect(
      await h.http.requestCount(forPath: LocalSessionUploadHarness.localAllPath) == 0,
      "two uploads of one session id in flight could land out of order")
    #expect(try rows(h, kind: .localSessionUpload).first?.state == .pending)
  }

  // MARK: - progressSynced: false (PSW.5)

  private func seedClosedSessionWithFinishedAssertion(
    _ h: LocalSessionUploadHarness
  ) async throws -> (sessionId: Int64, operationId: Int64, assertionId: Int64) {
    let seeded = try await h.seedClosedLocalSession(clientSessionId: "closed-session")
    let assertion = try h.outbox.enqueueProgress(
      accountId: h.accountId, entityKey: "item_fixture", podcastEpisodeId: nil,
      coalescingKey: OutboxStore.playbackFinishedCoalescingKeyPrefix + "seg-1", localSequence: 1,
      payload: OutboxProgressPayload(
        currentTime: 120, isFinished: true, accumulatedDeltaSeconds: 0, reachedAt: Self.now))
    return (seeded.sessionId, seeded.operationId, try #require(assertion.id))
  }

  @Test func progressSyncedFalseDropsThisDevicesUnsentPlaybackClaims() async throws {
    let h = try await LocalSessionUploadHarness()
    let seeded = try await seedClosedSessionWithFinishedAssertion(h)
    await h.http.stub(
      path: LocalSessionUploadHarness.localAllPath,
      responses: [localAllResponse(id: "closed-session", progressSynced: false)])

    await h.drainer.drainLocalSessionUploads()

    #expect(try h.fetchOperation(seeded.operationId) == nil, "the listening was kept, so the upload is done")
    #expect(
      try h.fetchOperation(seeded.assertionId) == nil,
      "the server's progress is newer, so the next pull adopts it instead of this device re-asserting")
  }

  enum OtherProgressSynced: Sendable, CaseIterable {
    case isTrue, absent, malformed

    var json: Any? {
      switch self {
      case .isTrue: true
      case .absent: nil
      case .malformed: "yes"
      }
    }
  }

  @Test(arguments: OtherProgressSynced.allCases)
  func anyOtherProgressSyncedKeepsThePlaybackClaims(progressSynced: OtherProgressSynced) async throws {
    let h = try await LocalSessionUploadHarness()
    let seeded = try await seedClosedSessionWithFinishedAssertion(h)
    await h.http.stub(
      path: LocalSessionUploadHarness.localAllPath,
      responses: [localAllResponse(id: "closed-session", progressSynced: progressSynced.json)])

    await h.drainer.drainLocalSessionUploads()

    #expect(try h.fetchOperation(seeded.operationId) == nil)
    #expect(try h.fetchOperation(seeded.assertionId) != nil, "true, absent and malformed behave as before")
  }
}
