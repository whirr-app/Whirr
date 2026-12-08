import Foundation
import GRDB
import Persistence
import TestSupport
import Testing

@testable import ABSApi
@testable import SyncEngine

/// The stale-write preflight (PSW.3, API-CONVENTIONS rule 11a). A progress PATCH overwrites the
/// server's row unconditionally and stamps it on arrival, so an automatic row reached more than
/// `staleWriteThreshold` ago first reads the server's row and sends only if nothing newer is there.
@Suite struct ProgressPreflightTests {
  private static let progressPath = "/api/me/progress/item_fixture"
  /// Whole seconds: the database keeps dates to the millisecond, so a sub-millisecond `now` would
  /// make the expected `lastUpdate` differ from the stored one by rounding.
  private static let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded())

  private func enqueue(
    _ h: LocalSessionUploadHarness, coalescingKey: String, currentTime: Double = 600,
    isFinished: Bool? = nil, reachedAt: Date?
  ) throws -> Int64 {
    try #require(
      try h.outbox.enqueueProgress(
        accountId: h.accountId, entityKey: "item_fixture", podcastEpisodeId: nil,
        coalescingKey: coalescingKey, localSequence: 1,
        payload: OutboxProgressPayload(
          currentTime: currentTime, isFinished: isFinished, accumulatedDeltaSeconds: 0, reachedAt: reachedAt)
      ).id)
  }

  private func serverRow(currentTime: Double, isFinished: Bool = false, lastUpdate: Date) -> HTTPResponse {
    let row: [String: Any] = [
      "id": "progress_fixture", "libraryItemId": "item_fixture", "currentTime": currentTime,
      "isFinished": isFinished, "lastUpdate": Int64(lastUpdate.timeIntervalSince1970 * 1_000),
    ]
    return HTTPResponse(
      statusCode: 200, headers: ["Content-Type": "application/json"],
      body: try! JSONSerialization.data(withJSONObject: row))
  }

  private let ok = HTTPResponse(statusCode: 200, headers: [:], body: Data())
  private let notFound = HTTPResponse(statusCode: 404, headers: [:], body: Data())

  private func patchBodies(_ h: LocalSessionUploadHarness) async throws -> [[String: Any]] {
    try await h.http.requests(forPath: Self.progressPath)
      .filter { $0.method == .patch }
      .map { try #require(JSONSerialization.jsonObject(with: $0.body ?? Data()) as? [String: Any]) }
  }

  // MARK: - Stale automatic rows

  @Test func aStaleSessionlessRowAgainstANewerServerRowSendsNothingAndIsDeleted() async throws {
    let h = try await LocalSessionUploadHarness()
    let reached = Self.now.addingTimeInterval(-3_600)
    let operationId = try enqueue(h, coalescingKey: OutboxStore.sessionlessProgressCoalescingKey, reachedAt: reached)
    await h.http.stub(
      path: Self.progressPath,
      responses: [serverRow(currentTime: 6_000, lastUpdate: reached.addingTimeInterval(600))])

    await h.drainer.drainOutbox(now: Self.now)

    #expect(try await patchBodies(h).isEmpty, "the iPad's newer 100:00 must not be overwritten by 10:00")
    #expect(try h.fetchOperation(operationId) == nil)
  }

  @Test func aStaleRowAgainstAnOlderServerRowSendsItsReachedAtAsLastUpdateInMilliseconds() async throws {
    let h = try await LocalSessionUploadHarness()
    let reached = Self.now.addingTimeInterval(-3_600)
    _ = try enqueue(h, coalescingKey: OutboxStore.sessionlessProgressCoalescingKey, reachedAt: reached)
    await h.http.stub(
      path: Self.progressPath,
      responses: [serverRow(currentTime: 60, lastUpdate: reached.addingTimeInterval(-600)), ok])

    await h.drainer.drainOutbox(now: Self.now)

    let body = try #require(try await patchBodies(h).first)
    #expect(body["currentTime"] as? Double == 600)
    #expect(
      (body["lastUpdate"] as? NSNumber)?.int64Value == Int64((reached.timeIntervalSince1970 * 1_000).rounded()),
      "the server keeps the device's time, so a later device's real listening still wins the next pull")
  }

  @Test func aStaleRowWithNoServerRowSends() async throws {
    let h = try await LocalSessionUploadHarness()
    let operationId = try enqueue(
      h, coalescingKey: OutboxStore.sessionGoneCoalescingKeyPrefix + "session-1",
      reachedAt: Self.now.addingTimeInterval(-3_600))
    await h.http.stub(path: Self.progressPath, responses: [notFound, ok])

    await h.drainer.drainOutbox(now: Self.now)

    #expect(try await patchBodies(h).count == 1)
    #expect(try h.fetchOperation(operationId) == nil)
  }

  @Test func aStaleFinishedAssertionAgainstAFinishedServerRowIsDropped() async throws {
    let h = try await LocalSessionUploadHarness()
    let reached = Self.now.addingTimeInterval(-3_600)
    let operationId = try enqueue(
      h, coalescingKey: OutboxStore.playbackFinishedCoalescingKeyPrefix + "seg-1", currentTime: 6_000,
      isFinished: true, reachedAt: reached)
    // Even an older stamp: re-asserting finished would only move the finished row's time.
    await h.http.stub(
      path: Self.progressPath,
      responses: [serverRow(currentTime: 6_000, isFinished: true, lastUpdate: reached.addingTimeInterval(-60))])

    await h.drainer.drainOutbox(now: Self.now)

    #expect(try await patchBodies(h).isEmpty)
    #expect(try h.fetchOperation(operationId) == nil)
  }

  @Test func aLegacyMirrorRowWithNoReachedAtNeverRewindsAStampedServerRow() async throws {
    let h = try await LocalSessionUploadHarness()
    let operationId = try enqueue(
      h, coalescingKey: OutboxStore.localSessionProgressCoalescingKey, reachedAt: nil)
    await h.http.stub(
      path: Self.progressPath, responses: [serverRow(currentTime: 60, lastUpdate: Self.now.addingTimeInterval(-86_400))]
    )

    await h.drainer.drainOutbox(now: Self.now)

    #expect(try await patchBodies(h).isEmpty, "a pre-v113 row's age is unknown, so it never overwrites")
    #expect(try h.fetchOperation(operationId) == nil)
  }

  @Test func aPreflightTransportFailureRetriesWithoutPatching() async throws {
    let h = try await LocalSessionUploadHarness()
    let operationId = try enqueue(
      h, coalescingKey: OutboxStore.sessionlessProgressCoalescingKey,
      reachedAt: Self.now.addingTimeInterval(-3_600))
    await h.http.stub(path: Self.progressPath, throwing: [URLError(.notConnectedToInternet)])

    await h.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })

    #expect(try await patchBodies(h).isEmpty)
    #expect(try h.fetchOperation(operationId)?.state == .retryWaiting)
  }

  // MARK: - Rows that skip the preflight

  @Test func aFreshAutomaticRowSendsWithoutAGetOrLastUpdate() async throws {
    let h = try await LocalSessionUploadHarness()
    _ = try enqueue(
      h, coalescingKey: OutboxStore.sessionlessProgressCoalescingKey, reachedAt: Self.now.addingTimeInterval(-30))
    await h.http.stub(path: Self.progressPath, responses: [ok])

    await h.drainer.drainOutbox(now: Self.now)

    let requests = await h.http.requests(forPath: Self.progressPath)
    #expect(requests.map(\.method) == [.patch])
    let body = try #require(try await patchBodies(h).first)
    #expect(body["lastUpdate"] == nil)
  }

  @Test func aStaleExplicitRowIsSentWithoutAGetOrLastUpdate() async throws {
    let h = try await LocalSessionUploadHarness()
    _ = try enqueue(
      h, coalescingKey: OutboxStore.explicitCoalescingKeyPrefix + "markFinished", isFinished: true,
      reachedAt: Self.now.addingTimeInterval(-86_400))
    await h.http.stub(path: Self.progressPath, responses: [ok])

    await h.drainer.drainOutbox(now: Self.now)

    let requests = await h.http.requests(forPath: Self.progressPath)
    #expect(requests.map(\.method) == [.patch], "a deliberate action overrides by intent")
    let body = try #require(try await patchBodies(h).first)
    #expect(body["lastUpdate"] == nil)
  }
}
