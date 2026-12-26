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

  private func serverRow(currentTime: Double, isFinished: Bool = false, lastUpdate: Date?) -> HTTPResponse {
    var row: [String: Any] = [
      "id": "progress_fixture", "libraryItemId": "item_fixture", "currentTime": currentTime,
      "isFinished": isFinished,
    ]
    if let lastUpdate { row["lastUpdate"] = Int64(lastUpdate.timeIntervalSince1970 * 1_000) }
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

  /// A sitting the server has open as "stream", with one `/sync` queued.
  private func seedStream(_ h: LocalSessionUploadHarness, place: Double, at now: Date) throws -> Int64 {
    let store = PlaybackSessionStore(database: h.database, outbox: h.outbox)
    let session = try store.startSession(
      accountId: h.accountId, clientSessionId: "stream", itemId: h.itemRowId, startedAt: now.addingTimeInterval(-15))
    let id = try #require(session.id)
    _ = try store.setServerSessionId(sessionId: id, serverSessionId: "stream")
    _ = try store.recordTick(
      sessionId: id,
      tick: PlaybackTick(
        globalPosition: place, isFinished: false, deltaSecondsSinceLastTick: 15, localSequence: 2,
        originKey: "device-uuid", segmentKey: "segment", now: now))
    return id
  }

  /// The server has answered everything the stream has sent.
  private func acknowledgeStream(_ h: LocalSessionUploadHarness, _ sessionId: Int64) async throws {
    try await h.database.writeAsync { db in
      try db.execute(sql: "DELETE FROM outboxOperation WHERE playbackSessionId = ?", arguments: [sessionId])
      try db.execute(
        sql: "UPDATE playbackSession SET acknowledgedActivityAt = lastActivityAt WHERE id = ?", arguments: [sessionId])
    }
  }

  private func setAttempts(_ h: LocalSessionUploadHarness, _ operationId: Int64, _ attempts: Int) async throws {
    try await h.database.writeAsync { db in
      try db.execute(
        sql: "UPDATE outboxOperation SET attempts = ? WHERE id = ?", arguments: [attempts, operationId])
    }
  }

  private func milliseconds(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1_000).rounded()) }

  private func stamp(_ body: [String: Any]) -> Int64? { (body["lastUpdate"] as? NSNumber)?.int64Value }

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

  // MARK: - Retries

  /// The first PATCH took effect but its reply was lost, so the row carries its arrival time. Sent
  /// again it would be stamped later still, and a place reached in between would look older.
  @Test func aFreshRowWhoseReplyWasLostIsNotSentTwice() async throws {
    let h = try await LocalSessionUploadHarness()
    let operationId = try enqueue(
      h, coalescingKey: OutboxStore.sessionGoneCoalescingKeyPrefix + "session-1",
      reachedAt: Self.now.addingTimeInterval(-5))
    await h.http.stub(path: Self.progressPath, throwing: [URLError(.networkConnectionLost)])
    await h.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })
    #expect(try h.fetchOperation(operationId)?.state == .retryWaiting)

    await h.http.stub(path: Self.progressPath, responses: [serverRow(currentTime: 600, lastUpdate: Self.now)])
    await h.drainer.drainOutbox(now: Self.now.addingTimeInterval(60), randomUnit: { 1 })

    let requests = await h.http.requests(forPath: Self.progressPath)
    #expect(requests.map(\.method) == [.patch, .get])
    #expect(try h.fetchOperation(operationId) == nil)
  }

  @Test func aFreshRowThatNeverArrivedIsSentAgain() async throws {
    let h = try await LocalSessionUploadHarness()
    let reached = Self.now.addingTimeInterval(-5)
    let operationId = try enqueue(
      h, coalescingKey: OutboxStore.sessionGoneCoalescingKeyPrefix + "session-1", reachedAt: reached)
    await h.http.stub(path: Self.progressPath, throwing: [URLError(.notConnectedToInternet)])
    await h.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })

    await h.http.stub(
      path: Self.progressPath,
      responses: [serverRow(currentTime: 60, lastUpdate: reached.addingTimeInterval(-600)), ok])
    await h.drainer.drainOutbox(now: Self.now.addingTimeInterval(60), randomUnit: { 1 })

    let requests = await h.http.requests(forPath: Self.progressPath)
    #expect(requests.map(\.method) == [.patch, .get, .patch])
    #expect(try h.fetchOperation(operationId) == nil)
  }

  /// The row's stamp can be this device's own earlier write, stamped when it arrived. It holds an
  /// older place, so the retried one never landed and is still wanted.
  @Test func aRetriedRowIsSentOverAnOlderPlaceStampedLater() async throws {
    let h = try await LocalSessionUploadHarness()
    let reached = Self.now.addingTimeInterval(-5)
    let operationId = try enqueue(
      h, coalescingKey: OutboxStore.sessionGoneCoalescingKeyPrefix + "session-2", reachedAt: reached)
    await h.http.stub(path: Self.progressPath, throwing: [URLError(.notConnectedToInternet)])
    await h.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })

    await h.http.stub(
      path: Self.progressPath,
      responses: [serverRow(currentTime: 60, lastUpdate: reached.addingTimeInterval(2)), ok])
    await h.drainer.drainOutbox(now: Self.now.addingTimeInterval(60), randomUnit: { 1 })

    let bodies = try await patchBodies(h)
    #expect(bodies.map { $0["currentTime"] as? Double } == [600, 600])
    #expect(
      (bodies.last?["lastUpdate"] as? NSNumber)?.int64Value
        == Int64((reached.timeIntervalSince1970 * 1_000).rounded()) + 2_001,
      "just after the row it replaces: earlier hides it from other devices, arrival time outranks later places")
    #expect(try h.fetchOperation(operationId) == nil)
  }

  /// The server has since taken a later place from this device, by its open sitting or by one that
  /// has closed and gone. Sending the retried place would move the book back to it.
  @Test(arguments: [true, false]) func aRetriedRowDoesNotReplaceALaterPlaceSentSince(stillOpen: Bool) async throws {
    let h = try await LocalSessionUploadHarness()
    let reached = Self.now.addingTimeInterval(-60)
    let operationId = try enqueue(
      h, coalescingKey: OutboxStore.sessionGoneCoalescingKeyPrefix + "session-1", reachedAt: reached)
    await h.http.stub(path: Self.progressPath, throwing: [URLError(.notConnectedToInternet)])
    await h.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })
    let sentAt = reached.addingTimeInterval(30)
    try await h.database.writeAsync { db in
      if stillOpen {
        var session = PlaybackSessionRecord(
          accountId: h.accountId, clientSessionId: "later", itemId: h.itemRowId, startedAt: reached,
          updatedAt: sentAt, globalPosition: 710, lastLocalSequence: 2, lastActivityAt: sentAt,
          acknowledgedActivityAt: sentAt)
        try session.insert(db)
      }
      var progress = MediaProgressRecord(
        accountId: h.accountId, itemId: h.itemRowId, currentTime: stillOpen ? 710 : 700, isFinished: false,
        localSequence: 2, origin: .local, originKey: "device-uuid")
      try progress.save(db)
    }

    await h.http.stub(path: Self.progressPath, responses: [serverRow(currentTime: 700, lastUpdate: sentAt), ok])
    await h.drainer.drainOutbox(now: Self.now.addingTimeInterval(20), randomUnit: { 1 })

    #expect(try await patchBodies(h).count == 1, "only the attempt that never arrived")
    #expect(try h.fetchOperation(operationId) == nil)
  }

  enum StreamPlace: CaseIterable { case queued, acknowledged }

  /// A stream has gone on past an older place. Its `/sync` leaves by its own queue and carries the later
  /// place, so whichever landed last would win: the older one is not sent, even when the row that would
  /// have shown the later place is missing or was read before it landed.
  @Test(arguments: StreamPlace.allCases, [0, 1])
  func anOlderPlaceIsNotSentBesideAStreamThatHasMovedOn(place: StreamPlace, earlierAttempts: Int) async throws {
    let h = try await LocalSessionUploadHarness()
    let reached = Self.now.addingTimeInterval(-60)
    let operationId = try enqueue(
      h, coalescingKey: OutboxStore.sessionGoneCoalescingKeyPrefix + "session-1", reachedAt: reached)
    let sessionId = try seedStream(h, place: 710, at: reached.addingTimeInterval(30))
    try await setAttempts(h, operationId, earlierAttempts)
    if place == .acknowledged { try await acknowledgeStream(h, sessionId) }
    await h.http.stub(path: "/api/session/stream/sync", responses: [ok])
    await h.http.stub(path: Self.progressPath, responses: earlierAttempts > 0 ? [notFound, ok] : [ok])

    await h.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })

    #expect(try await patchBodies(h).isEmpty)
    #expect(try h.fetchOperation(operationId) == nil)
    let syncs = await h.http.requests(forPath: "/api/session/stream/sync")
    #expect(syncs.count == (place == .queued ? 1 : 0))
  }

  /// A stale place reads the row first, and a stream seen to have moved on still overtakes it. The row
  /// alone would let the place through.
  @Test(arguments: StreamPlace.allCases) func aStalePlaceIsNotSentBesideAStreamEither(place: StreamPlace) async throws {
    let h = try await LocalSessionUploadHarness()
    let reached = Self.now.addingTimeInterval(-3_600)
    let operationId = try enqueue(h, coalescingKey: OutboxStore.sessionlessProgressCoalescingKey, reachedAt: reached)
    let sessionId = try seedStream(h, place: 710, at: Self.now.addingTimeInterval(-10))
    if place == .acknowledged { try await acknowledgeStream(h, sessionId) }
    await h.http.stub(path: "/api/session/stream/sync", responses: [ok])
    await h.http.stub(
      path: Self.progressPath,
      responses: [serverRow(currentTime: 60, lastUpdate: reached.addingTimeInterval(-600)), ok])

    await h.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })

    #expect(await h.http.requests(forPath: Self.progressPath).map(\.method) == [.get])
    #expect(try h.fetchOperation(operationId) == nil)
  }

  /// A `/sync` cannot carry a finish, and a choice the user made is never second-guessed.
  @Test func aFinishAndAnExplicitPlaceAreSentBesideAStreamThatHasMovedOn() async throws {
    let reached = Self.now.addingTimeInterval(-3_600)
    let older = serverRow(currentTime: 60, lastUpdate: reached.addingTimeInterval(-600))
    for (key, isFinished, expected) in [
      (OutboxStore.playbackFinishedCoalescingKeyPrefix + "seg-1", true, [HTTPMethod.get, .patch]),
      (OutboxStore.explicitCoalescingKeyPrefix + "seek", nil, [.patch]),
    ] as [(String, Bool?, [HTTPMethod])] {
      let h = try await LocalSessionUploadHarness()
      let operationId = try enqueue(h, coalescingKey: key, isFinished: isFinished, reachedAt: reached)
      try await acknowledgeStream(h, try seedStream(h, place: 710, at: Self.now.addingTimeInterval(-10)))
      try await setAttempts(h, operationId, 1)
      await h.http.stub(path: Self.progressPath, responses: expected.count == 2 ? [older, ok] : [ok])

      await h.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })

      #expect(await h.http.requests(forPath: Self.progressPath).map(\.method) == expected)
      #expect(try await patchBodies(h).map(stamp) == [isFinished == true ? milliseconds(reached) : nil])
      #expect(try h.fetchOperation(operationId) == nil)
    }
  }

  @Test(arguments: [true, false]) func onlyAStreamOfTheSameEpisodeCounts(sameEpisode: Bool) async throws {
    let h = try await LocalSessionUploadHarness()
    let reached = Self.now.addingTimeInterval(-60)
    let operationId = try enqueue(h, coalescingKey: OutboxStore.sessionlessProgressCoalescingKey, reachedAt: reached)
    let sessionId = try seedStream(h, place: 710, at: reached.addingTimeInterval(30))
    try await acknowledgeStream(h, sessionId)
    try await h.database.writeAsync { db in
      var ids: [Int64] = []
      for name in ["ep-1", "ep-2"] {
        var episode = PodcastEpisodeRecord(
          accountId: h.accountId, itemId: h.itemRowId, serverEpisodeId: name, title: name, lastSeenGeneration: 1)
        try episode.insert(db)
        ids.append(episode.id!)
      }
      try db.execute(
        sql: "UPDATE outboxOperation SET podcastEpisodeId = ? WHERE id = ?", arguments: [ids[0], operationId])
      try db.execute(
        sql: "UPDATE playbackSession SET podcastEpisodeId = ? WHERE id = ?",
        arguments: [sameEpisode ? ids[0] : ids[1], sessionId])
    }
    await h.http.stub(path: Self.progressPath + "/ep-1", responses: [ok])

    await h.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })

    let requests = await h.http.requests(forPath: Self.progressPath + "/ep-1")
    #expect(requests.map(\.method) == (sameEpisode ? [] : [.patch]))
    #expect(try h.fetchOperation(operationId) == nil)
  }

  /// A download heard later still than the stream needs the row to keep its own time, so the place goes
  /// with the time it was reached, and the download's upload puts the later place back.
  @Test func aPlaceBehindAStreamAndALaterDownloadIsSentWithItsOwnTime() async throws {
    let h = try await LocalSessionUploadHarness()
    let reached = Self.now.addingTimeInterval(-60)
    _ = try enqueue(h, coalescingKey: OutboxStore.sessionlessProgressCoalescingKey, reachedAt: reached)
    _ = try seedStream(h, place: 710, at: reached.addingTimeInterval(20))
    try await h.seedClosedLocalSession(currentTime: 800, updatedAt: reached.addingTimeInterval(40))
    let unavailable = HTTPResponse(statusCode: 503, headers: [:], body: Data())
    await h.http.stub(path: "/api/session/stream/sync", responses: [unavailable])
    await h.http.stub(
      path: Self.progressPath,
      responses: [serverRow(currentTime: 60, lastUpdate: reached.addingTimeInterval(-600)), ok])

    await h.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })

    #expect(await h.http.requests(forPath: Self.progressPath).map(\.method) == [.get, .patch])
    #expect(try await patchBodies(h).map(stamp) == [milliseconds(reached)])
  }

  // MARK: - What the row decides

  enum ServerRow: CaseIterable { case none, unstamped, older, equal, newer }

  /// A stale place gives way to a newer row, and is sent over any other even if the row already holds it.
  /// A recent one sent before is not judged by the row's time, which can be this device's own write
  /// arriving: it goes just after it.
  @Test(arguments: ServerRow.allCases, [true, false])
  func theRowDecidesWhetherAPlaceGoesAndWithWhatTime(row: ServerRow, isStale: Bool) async throws {
    let h = try await LocalSessionUploadHarness()
    let reached = Self.now.addingTimeInterval(isStale ? -3_600 : -60)
    let operationId = try enqueue(h, coalescingKey: OutboxStore.sessionlessProgressCoalescingKey, reachedAt: reached)
    if isStale == false { try await setAttempts(h, operationId, 1) }
    let place: Double = isStale ? 600 : 60
    let response =
      switch row {
      case .none: notFound
      case .unstamped: serverRow(currentTime: place, lastUpdate: nil)
      case .older: serverRow(currentTime: place, lastUpdate: reached.addingTimeInterval(-600))
      case .equal: serverRow(currentTime: place, lastUpdate: reached)
      case .newer: serverRow(currentTime: place, lastUpdate: reached.addingTimeInterval(5))
      }
    await h.http.stub(path: Self.progressPath, responses: [response, ok])

    await h.drainer.drainOutbox(now: Self.now, randomUnit: { 1 })

    let expected: Int64? =
      switch (row, isStale) {
      case (.newer, true): nil
      case (.newer, false): milliseconds(reached) + 5_001
      case (.equal, false): milliseconds(reached) + 1
      default: milliseconds(reached)
      }
    #expect(
      await h.http.requests(forPath: Self.progressPath).map(\.method) == (expected == nil ? [.get] : [.get, .patch]))
    #expect(try await patchBodies(h).map(stamp) == (expected.map { [$0] } ?? []))
    #expect(try h.fetchOperation(operationId) == nil)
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
