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

  /// The server takes a repeated upload again when a reset has since deleted the row, which undoes
  /// the reset.
  @Test func closingASessionTheServerAlreadyHasSendsNothing() async throws {
    let h = try await LocalSessionUploadHarness()
    let sessionId = try startLocalSession(h, clientSessionId: "open-session")
    try tick(h, sessionId: sessionId, position: 30, delta: 30, sequence: 1)
    await h.http.stub(
      path: LocalSessionUploadHarness.localAllPath,
      responses: [localAllResponse(id: "open-session", progressSynced: true)])
    await h.drainer.drainOutbox(now: Self.now)

    let closed = try h.sessionStore.closeLocalSession(
      sessionId: sessionId,
      tick: PlaybackSessionClose(
        globalPosition: 30, deltaSecondsSinceLastSend: 0, localSequence: 1, now: Self.now.addingTimeInterval(60)))
    await h.drainer.drainLocalSessionUploads()

    #expect(closed == nil, "nothing is left to send, so the session goes as it does once uploaded")
    #expect(try rows(h, kind: .localSessionUpload).isEmpty)
    #expect(await h.http.requestCount(forPath: LocalSessionUploadHarness.localAllPath) == 1)
  }

  @Test(arguments: [true, false])
  func closingASessionHeardSinceItsUploadSendsItAgain(isSaved: Bool) async throws {
    let h = try await LocalSessionUploadHarness()
    let sessionId = try startLocalSession(h, clientSessionId: "open-session")
    try tick(h, sessionId: sessionId, position: 30, delta: 30, sequence: 1)
    await h.http.stub(
      path: LocalSessionUploadHarness.localAllPath,
      responses: [localAllResponse(id: "open-session", progressSynced: true)])
    await h.drainer.drainOutbox(now: Self.now)

    let later = Self.now.addingTimeInterval(10)
    if isSaved {
      _ = try h.sessionStore.recordLocalTick(
        sessionId: sessionId,
        tick: PlaybackTick(
          globalPosition: 40, isFinished: false, deltaSecondsSinceLastTick: 10, localSequence: 2,
          originKey: "device-uuid", segmentKey: "seg-2", now: later))
    }
    _ = try h.sessionStore.closeLocalSession(
      sessionId: sessionId,
      tick: PlaybackSessionClose(
        globalPosition: 40, deltaSecondsSinceLastSend: isSaved ? 0 : 10, localSequence: 2, now: later))

    #expect(try rows(h, kind: .localSessionUpload).map(\.payloadAccumulatedDeltaSeconds) == [40])
  }

  /// An upload dropped for a clock that is too far ahead never reached the server.
  @Test func closingASessionWhoseUploadWasDroppedUnsentKeepsItsListening() async throws {
    let h = try await LocalSessionUploadHarness()
    try h.observedServerTime.recordObservation(accountId: h.accountId, offsetSeconds: -3_600, observedAt: Self.now)
    let sessionId = try startLocalSession(h, clientSessionId: "open-session")
    try tick(h, sessionId: sessionId, position: 30, delta: 30, sequence: 1)
    await h.drainer.drainOutbox(now: Self.now)
    #expect(try rows(h, kind: .localSessionProgress).isEmpty)
    #expect(await h.http.requestCount(forPath: LocalSessionUploadHarness.localAllPath) == 0)

    try close(h, sessionId: sessionId, position: 30)

    #expect(try rows(h, kind: .localSessionUpload).map(\.payloadAccumulatedDeltaSeconds) == [30])
  }

  /// The close is queued before the answer comes, and by then has nothing left to say.
  @Test(arguments: [true, false])
  func anUploadAnsweredAfterTheCloseLeavesOnlyWhatItDidNotCarry(isHeardSince: Bool) async throws {
    let h = try await LocalSessionUploadHarness()
    let sessionId = try startLocalSession(h, clientSessionId: "open-session")
    try tick(h, sessionId: sessionId, position: 30, delta: 30, sequence: 1)
    await h.http.hang(path: LocalSessionUploadHarness.localAllPath)
    let drain = Task { await h.drainer.drainOutbox(now: Self.now) }
    await h.http.waitUntilRequested(path: LocalSessionUploadHarness.localAllPath)
    if isHeardSince {
      _ = try h.sessionStore.recordLocalTick(
        sessionId: sessionId,
        tick: PlaybackTick(
          globalPosition: 40, isFinished: false, deltaSecondsSinceLastTick: 10, localSequence: 2,
          originKey: "device-uuid", segmentKey: "seg-2", now: Self.now.addingTimeInterval(10)))
    }
    try close(h, sessionId: sessionId, position: isHeardSince ? 40 : 30)
    #expect(try rows(h, kind: .localSessionUpload).count == 1)

    await h.http.release(
      path: LocalSessionUploadHarness.localAllPath,
      with: localAllResponse(id: "open-session", progressSynced: true))
    await drain.value

    #expect(
      try rows(h, kind: .localSessionUpload).map(\.payloadAccumulatedDeltaSeconds) == (isHeardSince ? [40] : []))
    let session = try h.database.read { db in try PlaybackSessionRecord.fetchOne(db, key: sessionId) }
    #expect((session == nil) == (isHeardSince == false))
  }

  private func close(_ h: LocalSessionUploadHarness, sessionId: Int64, position: Double) throws {
    _ = try h.sessionStore.closeLocalSession(
      sessionId: sessionId,
      tick: PlaybackSessionClose(
        globalPosition: position, deltaSecondsSinceLastSend: 0, localSequence: 2,
        now: Self.now.addingTimeInterval(60)))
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

  /// Closes a session while its in-progress upload is on the wire, then fails that upload.
  private func closeBehindAFailedInProgressUpload(_ h: LocalSessionUploadHarness) async throws {
    let sessionId = try startLocalSession(h, clientSessionId: "closed-session")
    try tick(h, sessionId: sessionId, position: 30, delta: 30, sequence: 1)
    let inProgress = try #require(try rows(h, kind: .localSessionProgress).first?.id)
    _ = try await h.outbox.transitionAsync(operationId: inProgress, to: .sending)
    _ = try h.sessionStore.closeLocalSession(
      sessionId: sessionId,
      tick: PlaybackSessionClose(globalPosition: 40, deltaSecondsSinceLastSend: 10, localSequence: 2, now: Self.now))
    _ = try await h.outbox.transitionAsync(operationId: inProgress, to: .retryWaiting, nextAttemptAt: Self.now)
  }

  /// With no progress row, the first upload creates one stamped on arrival, and the close would then
  /// be refused as older.
  @Test func anInProgressUploadLeftOverFromAClosedSessionGivesWayToItsClose() async throws {
    let h = try await LocalSessionUploadHarness()
    try await closeBehindAFailedInProgressUpload(h)
    await h.http.stub(
      path: LocalSessionUploadHarness.localAllPath,
      responses: [
        localAllResponse(id: "closed-session", progressSynced: true),
        localAllResponse(id: "closed-session", progressSynced: false),
      ])

    await h.drainer.drainOutbox(now: Self.now)

    let sessions = try await uploadedSessions(h)
    #expect(sessions.first?["currentTime"] as? Double == 40, "the close goes first, and in the same pass")
    #expect(sessions.first?["timeListening"] as? Double == 40)
    #expect(try await uploadedIDs(h).count == 1)
    #expect(try rows(h, kind: .localSessionProgress).isEmpty)
    #expect(try rows(h, kind: .localSessionUpload).isEmpty)
  }

  /// A close waiting for the user, or given up on, may never be sent. The earlier upload still can be.
  @Test(arguments: [OutboxOperationState.needsResolution, .deadLetter])
  func anInProgressUploadStillGoesWhenItsCloseIsParked(state: OutboxOperationState) async throws {
    let h = try await LocalSessionUploadHarness()
    try await closeBehindAFailedInProgressUpload(h)
    try await h.database.writeAsync { db in
      try db.execute(
        sql: "UPDATE outboxOperation SET state = ? WHERE operationKind = ?",
        arguments: [state.rawValue, OutboxOperationKind.localSessionUpload.rawValue])
    }
    await h.http.stub(
      path: LocalSessionUploadHarness.localAllPath,
      responses: [localAllResponse(id: "closed-session", progressSynced: true)])

    await h.drainer.drainOutbox(now: Self.now)

    #expect(try await uploadedSessions(h).first?["currentTime"] as? Double == 30)
    #expect(try rows(h, kind: .localSessionUpload).first?.state == state)
  }

  // MARK: - An older sitting waits for a later one

  private func uploadedIDs(_ h: LocalSessionUploadHarness) async throws -> [[String]] {
    try await h.http.requests(forPath: LocalSessionUploadHarness.localAllPath).map { request in
      let body = try #require(JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any])
      return try #require(body["sessions"] as? [[String: Any]]).compactMap { $0["id"] as? String }
    }
  }

  @Test func anOlderSittingWaitsUntilALaterOpenOneIsAnswered() async throws {
    let h = try await LocalSessionUploadHarness()
    try await h.seedClosedLocalSession(
      clientSessionId: "older", updatedAt: Self.now.addingTimeInterval(-60))
    let later = try startLocalSession(h, clientSessionId: "later")
    try tick(h, sessionId: later, position: 300, delta: 30, sequence: 2)
    await h.http.stub(path: LocalSessionUploadHarness.localAllPath, throwing: [URLError(.timedOut)])
    await h.http.stub(
      path: LocalSessionUploadHarness.localAllPath,
      responses: [
        localAllResponse(id: "later", progressSynced: true), localAllResponse(id: "older", progressSynced: false),
      ])

    await h.drainer.drainOutbox(now: Self.now)
    await h.drainer.drainLocalSessionUploads(now: Self.now)
    #expect(try await uploadedIDs(h) == [["later"]], "alone, the older one would create the server's row")

    await h.drainer.drainOutbox(now: Self.now.addingTimeInterval(4_000))
    #expect(try await uploadedIDs(h) == [["later"], ["later"], ["older"]], "the answer releases it at once")
  }

  @Test func aLaterSittingAlreadyAnsweredForHoldsNothingBack() async throws {
    let h = try await LocalSessionUploadHarness()
    let later = try startLocalSession(h, clientSessionId: "later")
    try tick(h, sessionId: later, position: 300, delta: 30, sequence: 2)
    await h.http.stub(
      path: LocalSessionUploadHarness.localAllPath,
      responses: [
        localAllResponse(id: "later", progressSynced: true), localAllResponse(id: "older", progressSynced: false),
      ])
    await h.drainer.drainOutbox(now: Self.now)
    try tick(h, sessionId: later, position: 315, delta: 15, sequence: 3)
    try await h.seedClosedLocalSession(
      clientSessionId: "older", updatedAt: Self.now.addingTimeInterval(-60))

    await h.drainer.drainLocalSessionUploads(now: Self.now)

    #expect(try await uploadedIDs(h) == [["later"], ["older"]])
  }

  @Test func anOlderSittingWaitsForALaterClosedOneToBeRetried() async throws {
    let h = try await LocalSessionUploadHarness()
    try await h.seedClosedLocalSession(
      clientSessionId: "older", updatedAt: Self.now.addingTimeInterval(-60))
    let later = try await h.seedClosedLocalSession(clientSessionId: "later", updatedAt: Self.now)
    _ = try await h.outbox.transitionAsync(operationId: later.operationId, to: .sending)
    try await h.database.writeAsync { db in
      try db.execute(
        sql: "UPDATE outboxOperation SET state = ?, nextAttemptAt = ? WHERE id = ?",
        arguments: [
          OutboxOperationState.retryWaiting.rawValue, Self.now.addingTimeInterval(30), later.operationId,
        ])
    }
    await h.http.stub(
      path: LocalSessionUploadHarness.localAllPath,
      responses: [makeLocalAllResponse([(id: "later", success: true), (id: "older", success: true)])])

    await h.drainer.drainLocalSessionUploads(now: Self.now)
    #expect(try await uploadedIDs(h).isEmpty)

    await h.drainer.drainLocalSessionUploads(now: Self.now.addingTimeInterval(31))
    #expect(try await uploadedIDs(h) == [["later", "older"]])
  }

  // MARK: - progressSynced: false (PSW.5)

  private func seedClosedSessionWithFinishedAssertion(
    _ h: LocalSessionUploadHarness
  ) async throws -> (sessionId: Int64, operationId: Int64, assertionId: Int64) {
    let seeded = try await h.seedClosedLocalSession(clientSessionId: "closed-session", updatedAt: Self.now)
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

  /// An older sitting is refused as a matter of course once a newer one has been sent, so its
  /// refusal says nothing about what was heard after it.
  @Test func progressSyncedFalseKeepsWhatWasHeardAfterTheRefusedSession() async throws {
    let h = try await LocalSessionUploadHarness()
    let later = try startLocalSession(h, clientSessionId: "later-session")
    try tick(h, sessionId: later, position: 300, delta: 30, sequence: 2)
    await h.http.stub(
      path: LocalSessionUploadHarness.localAllPath,
      responses: [
        localAllResponse(id: "later-session", progressSynced: true),
        localAllResponse(id: "closed-session", progressSynced: false),
      ])
    await h.drainer.drainOutbox(now: Self.now)
    try tick(h, sessionId: later, position: 6_000, delta: 14, sequence: 3, isFinished: true)
    try await h.seedClosedLocalSession(
      clientSessionId: "closed-session", updatedAt: Self.now.addingTimeInterval(-60))

    await h.drainer.drainLocalSessionUploads(now: Self.now)

    #expect(try rows(h, kind: .localSessionUpload).isEmpty)
    #expect(try rows(h, kind: .localSessionProgress).map(\.playbackSessionId) == [later])
    #expect(try rows(h, kind: .progress).count == 1, "the later sitting's finish")
  }

  /// An open session's upload carries the time its row was written, and playback goes on while it
  /// is in flight.
  @Test func aRefusedInProgressUploadDropsOnlyTheFinishReachedBeforeIt() async throws {
    let h = try await LocalSessionUploadHarness()
    let sessionId = try startLocalSession(h, clientSessionId: "open-session")
    try tick(h, sessionId: sessionId, position: 30, delta: 30, sequence: 1)
    let upload = try #require(try rows(h, kind: .localSessionProgress).first?.id)
    for (segment, offset) in [("before", -10.0), ("after", 10.0)] {
      _ = try h.outbox.enqueueProgress(
        accountId: h.accountId, entityKey: "item_fixture", podcastEpisodeId: nil,
        coalescingKey: OutboxStore.playbackFinishedCoalescingKeyPrefix + segment, localSequence: 1,
        payload: OutboxProgressPayload(
          currentTime: 6_000, isFinished: true, accumulatedDeltaSeconds: 0,
          reachedAt: Self.now.addingTimeInterval(offset)))
    }

    try await h.sessionStore.acknowledgeLocalSessionProgress(
      operationId: upload, sessionId: sessionId, progressNotSynced: true)

    #expect(
      try rows(h, kind: .progress).map(\.coalescingKey)
        == [OutboxStore.playbackFinishedCoalescingKeyPrefix + "after"])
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
