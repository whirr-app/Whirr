import Foundation
import GRDB
import Persistence
import TestSupport
import Testing

@testable import ABSApi
@testable import SyncEngine

/// A title finished and then played again before either was sent (API-CONVENTIONS rule 11). The
/// server refuses listening older than its row, so the finish must not leave the row stamped later
/// than the replay.
@Suite struct FinishThenReplayTests {
  private static let bookPath = "/api/me/progress/item_fixture"
  private static let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded())
  /// A finish reached under and over `staleWriteThreshold` ago.
  static let ages: [TimeInterval] = [60, 3_600]

  @Test(arguments: ages) func aFinishThatMakesTheRowIsSentAgainWithItsOwnTime(age: TimeInterval) async throws {
    let h = try await LocalSessionUploadHarness()
    let reached = Self.now.addingTimeInterval(-age)
    let operationId = try await finish(h, reachedAt: reached)
    try await h.seedClosedLocalSession(currentTime: 21, updatedAt: reached.addingTimeInterval(20))
    await h.http.stub(path: Self.bookPath, responses: [notFound, ok, ok])

    await h.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })

    #expect(await methods(h) == [.get, .patch, .patch])
    let bodies = try await patchBodies(h)
    #expect(bodies.map { $0["isFinished"] as? Bool } == [true, true])
    #expect(stamp(bodies.last) == milliseconds(reached))
    #expect(try h.fetchOperation(operationId) == nil)
  }

  /// Nothing waits behind it, so the arrival time is as good as any and one PATCH is enough.
  @Test func aFinishWithNoReplayIsSentOnce() async throws {
    let h = try await LocalSessionUploadHarness()
    let reached = Self.now.addingTimeInterval(-3_600)
    _ = try await finish(h, reachedAt: reached)
    try await h.seedClosedLocalSession(currentTime: 6_000, updatedAt: reached)
    await h.http.stub(path: Self.bookPath, responses: [notFound, ok])

    await h.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })

    #expect(await methods(h) == [.get, .patch])
  }

  /// A recent finish used to be stamped on arrival, which is after the replay.
  @Test func aRecentFinishDoesNotStampAnExistingRowLaterThanTheReplay() async throws {
    let h = try await LocalSessionUploadHarness()
    let reached = Self.now.addingTimeInterval(-60)
    _ = try await finish(h, reachedAt: reached)
    try await h.seedClosedLocalSession(currentTime: 21, updatedAt: reached.addingTimeInterval(20))
    await h.http.stub(
      path: Self.bookPath, responses: [serverRow(currentTime: 60, lastUpdate: reached.addingTimeInterval(-600)), ok])

    await h.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })

    #expect(try await patchBodies(h).map(stamp) == [milliseconds(reached)])
  }

  /// Either PATCH may have landed without its reply, so one is sent again at once: a later retry could
  /// not tell this device's row from another's.
  @Test(arguments: [0, 1]) func oneUnansweredPatchIsSentAgain(failing: Int) async throws {
    let h = try await LocalSessionUploadHarness()
    let reached = Self.now.addingTimeInterval(-3_600)
    let operationId = try await finish(h, reachedAt: reached)
    try await h.seedClosedLocalSession(currentTime: 21, updatedAt: reached.addingTimeInterval(20))
    var patches = [ok, ok, ok]
    patches[failing] = gatewayError
    await h.http.stub(path: Self.bookPath, responses: [notFound] + patches)

    await h.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })

    #expect(await methods(h) == [.get, .patch, .patch, .patch])
    #expect(try h.fetchOperation(operationId) == nil)
  }

  /// A refusal did nothing, and one lost reply is all that is allowed for.
  @Test(arguments: [[502, 502], [429], [500], [200, 429]]) func anyOtherFailureWaitsForTheNextRetry(statuses: [Int])
    async throws
  {
    let h = try await LocalSessionUploadHarness()
    let reached = Self.now.addingTimeInterval(-3_600)
    let operationId = try await finish(h, reachedAt: reached)
    try await h.seedClosedLocalSession(currentTime: 21, updatedAt: reached.addingTimeInterval(20))
    await h.http.stub(
      path: Self.bookPath,
      responses: [notFound] + statuses.map { HTTPResponse(statusCode: $0, headers: [:], body: Data()) })

    await h.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })

    #expect(await methods(h) == [.get] + statuses.map { _ in .patch })
    #expect(try h.fetchOperation(operationId)?.state == .retryWaiting)
  }

  /// Another device finished the same book later, at the same place, with one write that made the row.
  /// This device's finish was tried before but never arrived. Moving the stamp back would let the
  /// replay win.
  @Test(arguments: ages, [0, -7_200] as [TimeInterval])
  func aLaterFinishElsewhereKeepsItsTime(age: TimeInterval, rowAge: TimeInterval) async throws {
    let h = try await LocalSessionUploadHarness()
    let reached = Self.now.addingTimeInterval(-age)
    let operationId = try await finish(h, reachedAt: reached, attempts: 1)
    try await h.seedClosedLocalSession(currentTime: 21, updatedAt: reached.addingTimeInterval(20))
    await h.http.stub(
      path: Self.bookPath,
      responses: [
        serverRow(
          currentTime: 6_000, isFinished: true, lastUpdate: reached.addingTimeInterval(40),
          startedAt: reached.addingTimeInterval(40 + rowAge)), ok,
      ])

    await h.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })

    #expect(try await patchBodies(h).isEmpty)
    #expect(try h.fetchOperation(operationId) == nil)
  }

  /// The replay reached the server first, so the title is no longer finished there or here, and the older
  /// finish would bring it back. A title this device still shows as finished needs its finish sent.
  @Test(arguments: [true, false]) func aFinishBehindASentReplayIsDroppedUnlessStillFinished(
    stillFinished: Bool
  ) async throws {
    let h = try await LocalSessionUploadHarness()
    let reached = Self.now.addingTimeInterval(-60)
    let sentAt = reached.addingTimeInterval(10)
    let operationId = try await finish(h, reachedAt: reached)
    try await h.database.writeAsync { db in
      var sent = PlaybackSessionRecord(
        accountId: h.accountId, clientSessionId: "sent", itemId: h.itemRowId, startedAt: reached,
        updatedAt: sentAt, isOffline: true, globalPosition: 21, lastLocalSequence: 2, lastActivityAt: sentAt,
        acknowledgedActivityAt: sentAt)
      try sent.insert(db)
    }
    try await h.seedClosedLocalSession(
      currentTime: stillFinished ? 6_000 : 31, isFinished: stillFinished, updatedAt: reached.addingTimeInterval(20))
    await h.http.stub(path: Self.bookPath, responses: [serverRow(currentTime: 21, lastUpdate: sentAt), ok])

    await h.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })

    #expect(try await patchBodies(h).map(stamp) == (stillFinished ? [milliseconds(sentAt) + 1] : []))
    #expect(try h.fetchOperation(operationId) == nil)
  }

  /// The server takes a stream's `/sync` whatever its time, so there is nothing to protect. Reading the row
  /// first would only leave time for the live session to move the place on before this puts it back.
  @Test func aRecentPlaceBehindALiveStreamGoesAtOnce() async throws {
    let h = try await LocalSessionUploadHarness()
    let reached = Self.now.addingTimeInterval(-10)
    _ = try await finish(h, reachedAt: reached)
    let live = try await h.seedClosedLocalSession(currentTime: 21, updatedAt: reached.addingTimeInterval(5))
    try await h.database.writeAsync { db in
      try db.execute(sql: "UPDATE playbackSession SET isOffline = 0 WHERE id = ?", arguments: [live.sessionId])
    }
    await h.http.stub(path: Self.bookPath, responses: [ok])

    await h.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })

    #expect(await methods(h) == [.patch])
  }

  /// Only the episode's own listening counts: another episode of the show has its own row.
  @Test(arguments: [true, false]) func anEpisodeIsTreatedLikeABook(sameEpisode: Bool) async throws {
    let h = try await LocalSessionUploadHarness()
    let reached = Self.now.addingTimeInterval(-3_600)
    let finished = try await insertEpisode(h, "ep-1")
    let other = try await insertEpisode(h, "ep-2")
    _ = try await finish(h, reachedAt: reached, episode: finished)
    let replay = try await h.seedClosedLocalSession(currentTime: 21, updatedAt: reached.addingTimeInterval(20))
    try await h.database.writeAsync { db in
      try db.execute(
        sql: "UPDATE playbackSession SET podcastEpisodeId = ? WHERE id = ?",
        arguments: [sameEpisode ? finished : other, replay.sessionId])
    }
    let path = Self.bookPath + "/ep-1"
    await h.http.stub(path: path, responses: [notFound, ok, ok])

    await h.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })

    #expect(await methods(h, path: path) == (sameEpisode ? [.get, .patch, .patch] : [.get, .patch]))
  }

  // MARK: - Fixtures

  private let ok = HTTPResponse(statusCode: 200, headers: [:], body: Data())
  private let gatewayError = HTTPResponse(statusCode: 502, headers: [:], body: Data())
  private let notFound = HTTPResponse(statusCode: 404, headers: [:], body: Data())

  /// `attempts` is how many sends have already gone unanswered.
  private func finish(
    _ h: LocalSessionUploadHarness, reachedAt: Date, attempts: Int = 0, episode: Int64? = nil
  ) async throws -> Int64 {
    let id = try #require(
      try h.outbox.enqueueProgress(
        accountId: h.accountId, entityKey: "item_fixture", podcastEpisodeId: episode,
        coalescingKey: OutboxStore.playbackFinishedCoalescingKeyPrefix + "seg-1", localSequence: 1,
        payload: OutboxProgressPayload(
          currentTime: 6_000, isFinished: true, accumulatedDeltaSeconds: 0, reachedAt: reachedAt)
      ).id)
    try await h.database.writeAsync { db in
      try db.execute(sql: "UPDATE outboxOperation SET attempts = ? WHERE id = ?", arguments: [attempts, id])
    }
    return id
  }

  private func insertEpisode(_ h: LocalSessionUploadHarness, _ serverId: String) async throws -> Int64 {
    try await h.database.writeAsync { db in
      var episode = PodcastEpisodeRecord(
        accountId: h.accountId, itemId: h.itemRowId, serverEpisodeId: serverId, title: serverId,
        lastSeenGeneration: 1)
      try episode.insert(db)
      return episode.id!
    }
  }

  private func serverRow(
    currentTime: Double, isFinished: Bool = false, lastUpdate: Date, startedAt: Date? = nil
  ) -> HTTPResponse {
    let row: [String: Any] = [
      "id": "progress_fixture", "libraryItemId": "item_fixture", "currentTime": currentTime,
      "isFinished": isFinished, "lastUpdate": milliseconds(lastUpdate),
      "startedAt": milliseconds(startedAt ?? lastUpdate.addingTimeInterval(-60)),
    ]
    return HTTPResponse(
      statusCode: 200, headers: ["Content-Type": "application/json"],
      body: try! JSONSerialization.data(withJSONObject: row))
  }

  private func milliseconds(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1_000).rounded()) }

  private func stamp(_ body: [String: Any]?) -> Int64? { (body?["lastUpdate"] as? NSNumber)?.int64Value }

  private func methods(_ h: LocalSessionUploadHarness, path: String = bookPath) async -> [HTTPMethod] {
    await h.http.requests(forPath: path).map(\.method)
  }

  private func patchBodies(_ h: LocalSessionUploadHarness) async throws -> [[String: Any]] {
    try await h.http.requests(forPath: Self.bookPath)
      .filter { $0.method == .patch }
      .map { try #require(JSONSerialization.jsonObject(with: $0.body ?? Data()) as? [String: Any]) }
  }
}
