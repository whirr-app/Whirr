import Foundation
import GRDB
import Persistence
import TestSupport
import Testing

@testable import ABSApi
@testable import SyncEngine

/// A reset deletes the server row it finds when it is sent. Listening recorded after the reset must
/// not reach the server first, or the delayed DELETE erases it.
@Suite("Listening resumed after an unsent reset")
struct ResetBeforeListeningTests {
  private static let resetPass = Date(timeIntervalSince1970: 1_700_000_000)
  private static let retryPass = resetPass.addingTimeInterval(BackoffPolicy.baseDelay)
  private static let progressPath = "/api/me/progress/\(ProgressResetHarness.serverItemID)"
  private static let deletePath = "/api/me/progress/row-x"
  private static let syncPath = "/api/session/server-session/sync"
  private static let uploadPath = "/api/session/local-all"

  @Test func resumedOnlineListeningWaitsForTheReset() async throws {
    let harness = try await makeHarness()
    try await reset(harness)
    try listen(harness, to: 30)

    await harness.drainer.drainOutbox(now: Self.resetPass, randomUnit: { 1 })
    #expect(paths(harness) == [Self.progressPath], "the reset failed, so nothing may overtake it")

    await harness.drainer.drainOutbox(now: Self.retryPass, randomUnit: { 1 })
    #expect(paths(harness).dropFirst() == [Self.progressPath, Self.deletePath, Self.progressPath, Self.syncPath])
    #expect(try queuedCount(harness) == 0)
  }

  /// The upload drain runs on its own triggers, so the reset has to release it.
  @Test func resumedOfflineListeningUploadsOnceTheResetIsDone() async throws {
    let harness = try await makeHarness()
    try await reset(harness)
    let sessionId = try listen(harness, to: 30, offline: true)
    _ = try sessionStore(harness).closeLocalSession(
      sessionId: sessionId,
      tick: PlaybackSessionClose(
        globalPosition: 30, deltaSecondsSinceLastSend: 0, localSequence: 11, now: Self.resetPass))

    await harness.drainer.drainOutbox(now: Self.resetPass, randomUnit: { 1 })
    await harness.drainer.drainLocalSessionUploads(now: Self.resetPass, randomUnit: { 1 })
    #expect(paths(harness) == [Self.progressPath], "the reset failed, so nothing may overtake it")

    await harness.drainer.drainOutbox(now: Self.retryPass, randomUnit: { 1 })
    #expect(paths(harness).dropFirst() == [Self.progressPath, Self.deletePath, Self.progressPath, Self.uploadPath])
    #expect(try queuedCount(harness) == 0)
  }

  /// A reset held for the user may never be sent, so it must not hold listening back.
  @Test func aHeldResetDoesNotWithholdListening() async throws {
    let harness = try await makeHarness()
    try await reset(harness)
    try listen(harness, to: 30)
    let resetId = try #require(try harness.queuedOperations().first?.id)
    try harness.store.transition(operationId: resetId, to: .needsResolution)

    await harness.drainer.drainOutbox(now: Self.resetPass, randomUnit: { 1 })

    #expect(paths(harness) == [Self.syncPath])
  }

  @Test func aBookResetDoesNotWithholdAnEpisodeOfTheSameItem() async throws {
    let harness = try await makeHarness()
    try await reset(harness)
    let episodeId = try await harness.database.writeAsync { db -> Int64 in
      var episode = PodcastEpisodeRecord(
        accountId: harness.accountId, itemId: harness.itemId, serverEpisodeId: "episode", title: "Episode",
        lastSeenGeneration: 1)
      try episode.insert(db)
      return try #require(episode.id)
    }
    try listen(harness, to: 30, episodeId: episodeId)

    await harness.drainer.drainOutbox(now: Self.resetPass, randomUnit: { 1 })

    #expect(paths(harness).contains(Self.syncPath))
  }

  /// Sent after the DELETE, a zeroed position would recreate the row the reset removed.
  @Test func listeningFromBeforeTheResetIsNotWithheld() async throws {
    let harness = try await makeHarness()
    try listen(harness, to: 30)
    try await reset(harness)

    await harness.drainer.drainOutbox(now: Self.resetPass, randomUnit: { 1 })

    let sync = try #require(harness.http.requests.first { $0.url.path == Self.syncPath })
    let body = try #require(JSONSerialization.jsonObject(with: sync.body ?? Data()) as? [String: Any])
    #expect(body["currentTime"] as? Double == 0)
    #expect(body["timeListened"] as? Double == 15)
  }

  // MARK: - Fixtures

  /// The first progress read fails; the retry finds row X, deletes it and finds nothing left.
  private func makeHarness() async throws -> ProgressResetHarness {
    let progressReads = Locked(0)
    let http = FakeHTTPClient { request in
      switch request.url.path {
      case Self.progressPath:
        let read = progressReads.withValue { count -> Int in
          count += 1
          return count
        }
        if read == 1 { return HTTPResponse(statusCode: 503, headers: [:], body: Data()) }
        if read > 2 { return HTTPResponse(statusCode: 404, headers: [:], body: Data()) }
        return HTTPResponse(
          statusCode: 200, headers: [:], body: Data(#"{"id":"row-x","lastUpdate":1699999000000}"#.utf8))
      case Self.uploadPath:
        return makeLocalAllResponse([(id: "client-session", success: true)])
      default:
        return HTTPResponse(statusCode: 200, headers: [:], body: Data())
      }
    }
    return try await makeProgressResetHarness(http: http, seedCurrentTime: 1_200)
  }

  private func reset(_ harness: ProgressResetHarness) async throws {
    try await harness.intents.resetProgressAsync(
      itemID: ProgressResetHarness.serverItemID, originKey: "fixture-client")
  }

  private func sessionStore(_ harness: ProgressResetHarness) -> PlaybackSessionStore {
    PlaybackSessionStore(database: harness.database, outbox: harness.store)
  }

  @discardableResult
  private func listen(
    _ harness: ProgressResetHarness, to position: Double, offline: Bool = false, episodeId: Int64? = nil
  ) throws -> Int64 {
    let store = sessionStore(harness)
    let session = try store.startSession(
      accountId: harness.accountId, clientSessionId: "client-session", itemId: harness.itemId,
      podcastEpisodeId: episodeId, startedAt: Self.resetPass.addingTimeInterval(-30), isOffline: offline)
    let sessionId = try #require(session.id)
    if offline == false {
      _ = try store.setServerSessionId(sessionId: sessionId, serverSessionId: "server-session")
    }
    let tick = PlaybackTick(
      globalPosition: position, isFinished: false, deltaSecondsSinceLastTick: 15, localSequence: 10,
      originKey: "fixture-client", segmentKey: "segment", now: Self.resetPass)
    if offline {
      _ = try store.recordLocalTick(sessionId: sessionId, tick: tick)
    } else {
      _ = try store.recordTick(sessionId: sessionId, tick: tick)
    }
    return sessionId
  }

  private func paths(_ harness: ProgressResetHarness) -> [String] {
    harness.http.requests.map(\.url.path)
  }

  private func queuedCount(_ harness: ProgressResetHarness) throws -> Int {
    try harness.database.read { db in try OutboxOperationRecord.fetchCount(db) }
  }
}
