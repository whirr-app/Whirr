import Foundation
import GRDB
import Persistence
import TestSupport
import Testing

@testable import ABSApi
@testable import SyncEngine

/// Two session start/close paths, driven through `PlaybackSessionCoordinator`,
/// `SyncEngine.refresh()` and `OutboxDrainer` with the offline harness and the fake transport.
///
/// 1. A local session that was opened but never listened to (no activity tick) must not upload a
///    `local-all` row: its opening position could rewind newer listening.
/// 2. `/play` disagreement requires a newer observation before replacing a cached position. An
///    unacknowledged local write still wins.
@Suite struct SessionStartAndCloseAuditTests {

  // MARK: - Opened-only local session

  @Test func anOpenedOnlyLocalSessionSendsNoLocalAllUploadAndDoesNotLinger() async throws {
    let h = try await OfflinePlaybackHarness()
    let itemRowId = try await h.makeItem(serverItemId: "item-opened-only")
    try h.completeDownload(itemRowId: itemRowId, orderIndex: 0, fileDurationSeconds: 3_600)
    try await h.seedLocalProgress(itemRowId: itemRowId, currentTime: 1_800)
    let localAll = LocalAllRecorder.install(on: h.http)
    let coordinator = try h.makeCoordinator()

    _ = try await coordinator.startSession(itemID: "item-opened-only", episodeID: nil)
    let sessionId = try #require(try h.sessionStore.fetchActiveOfflineSession(accountId: h.accountId)?.id)
    try await coordinator.stopSession()
    await coordinator.waitForDrainCompletion()
    await makeLocalAllDrainer(h).drainLocalSessionUploads()

    #expect(localAll.sessions().isEmpty, "no listening happened, so nothing is uploaded")
    let session = try h.sessionStore.fetchSession(id: sessionId)
    #expect(session?.state != .closedAwaitingUpload, "the row must not linger awaiting an upload that never comes")
    #expect(try h.localSessionUploadRows(sessionId: sessionId).isEmpty)
  }

  @Test func switchingAwayFromAnOpenedOnlyLocalSessionNeverUploadsPositionZeroOverLocalProgress() async throws {
    let h = try await OfflinePlaybackHarness()
    let first = try await h.makeItem(serverItemId: "item-first")
    try h.completeDownload(itemRowId: first, orderIndex: 0, fileDurationSeconds: 3_600)
    try await h.seedLocalProgress(itemRowId: first, currentTime: 1_800)
    let second = try await h.makeItem(serverItemId: "item-second")
    try h.completeDownload(itemRowId: second, orderIndex: 0, fileDurationSeconds: 600)
    let localAll = LocalAllRecorder.install(on: h.http)
    let coordinator = try h.makeCoordinator()

    _ = try await coordinator.startSession(itemID: "item-first", episodeID: nil)
    _ = try await coordinator.startSession(itemID: "item-second", episodeID: nil)
    await makeLocalAllDrainer(h).drainLocalSessionUploads()

    let forFirst = localAll.sessions().filter { $0["libraryItemId"] as? String == "item-first" }
    #expect(
      forFirst.allSatisfy { ($0["currentTime"] as? Double ?? 0) != 0 },
      "an upload for a book with 1,800 s of local progress must never carry currentTime 0: \(forFirst)")
    #expect(forFirst.isEmpty, "the opened-only session never had activity: \(forFirst)")
  }

  @Test func aSeekWithoutListeningIsStillUploadedOnClose() async throws {
    let h = try await OfflinePlaybackHarness()
    let item = try await h.makeItem(serverItemId: "seek")
    try h.completeDownload(itemRowId: item, orderIndex: 0, fileDurationSeconds: 3600)
    let coordinator = try h.makeCoordinator()
    _ = try await coordinator.startSession(itemID: "seek", episodeID: nil)
    let id = try #require(try h.sessionStore.fetchActiveOfflineSession(accountId: h.accountId)?.id)
    await coordinator.recordProgressTick(
      itemID: "seek", episodeID: nil, currentTime: 800, listenedDelta: 0, isFinished: false, isSeek: true)
    try await coordinator.stopSession()
    await coordinator.waitForDrainCompletion()
    let upload = try #require(try h.localSessionUploadRows(sessionId: id).first)
    #expect(upload.payloadCurrentTime == 800)
    #expect(upload.payloadAccumulatedDeltaSeconds == 0)
  }

  @Test func anUntouchedLocalSessionResumedAfterRelaunchStartsAtItsStartPosition() async throws {
    let h = try await OfflinePlaybackHarness()
    let itemRowId = try await h.makeItem(serverItemId: "item-untouched")
    try h.completeDownload(itemRowId: itemRowId, orderIndex: 0, fileDurationSeconds: 3_600)
    try await h.seedLocalProgress(itemRowId: itemRowId, currentTime: 1_800)
    _ = try await h.makeCoordinator().startSession(itemID: "item-untouched", episodeID: nil)

    let resumed = try await h.makeFreshCoordinatorForRelaunch().startSession(
      itemID: "item-untouched", episodeID: nil)

    #expect(resumed.startPosition == 1_800, "not the row default of 0")
  }

  @Test func aLocalSessionLeftBehindByTheSavedPlaceIsClosedNotResumed() async throws {
    let h = try await OfflinePlaybackHarness()
    let itemRowId = try await h.makeItem(serverItemId: "item-left-behind")
    try h.completeDownload(itemRowId: itemRowId, orderIndex: 0, fileDurationSeconds: 7_200)
    let coordinator = try h.makeCoordinator()
    _ = try await coordinator.startSession(itemID: "item-left-behind", episodeID: nil)
    await coordinator.recordProgressTick(
      itemID: "item-left-behind", episodeID: nil, currentTime: 90, listenedDelta: 90, isFinished: false, isSeek: false)
    let stale = try #require(try h.sessionStore.fetchActiveOfflineSession(accountId: h.accountId))
    try #require(stale.globalPosition == 90 && stale.listenedDeltaSeconds == 90, "setup: the tick was saved")
    try await h.database.writeAsync { db in
      _ = try MediaProgressRecord.filter(Column("itemId") == itemRowId)
        .updateAll(db, Column("currentTime").set(to: 5_062))
    }

    let resumed = try await h.makeFreshCoordinatorForRelaunch().startSession(
      itemID: "item-left-behind", episodeID: nil)

    #expect(resumed.startPosition == 5_062)
    let staleID = try #require(stale.id)
    let upload = try #require(try h.localSessionUploadRows(sessionId: staleID).first)
    #expect(upload.payloadCurrentTime == 90)
    #expect(upload.payloadAccumulatedDeltaSeconds == 90, "the sitting's listening is still uploaded")
    #expect(upload.reachedAt == stale.lastActivityAt, "stamped when it was heard, so the newer place wins")
  }

  /// The finish takes the sitting's own place with it, so the two agree; the sitting is over anyway.
  @Test func aLocalSessionLeftOpenIsClosedNotResumedOnceItsTitleIsMarkedFinished() async throws {
    let h = try await OfflinePlaybackHarness()
    let itemRowId = try await h.makeItem(serverItemId: "item-finished")
    try h.completeDownload(itemRowId: itemRowId, orderIndex: 0, fileDurationSeconds: 7_200)
    let coordinator = try h.makeCoordinator()
    _ = try await coordinator.startSession(itemID: "item-finished", episodeID: nil)
    await coordinator.recordProgressTick(
      itemID: "item-finished", episodeID: nil, currentTime: 90, listenedDelta: 90, isFinished: false, isSeek: false)
    let leftOpen = try #require(try h.sessionStore.fetchActiveOfflineSession(accountId: h.accountId))
    try ItemProgressIntentStore(database: h.database).setProgress(
      itemID: "item-finished", currentTime: 7_200, isFinished: true, originKey: "client")

    _ = try await h.makeFreshCoordinatorForRelaunch().startSession(itemID: "item-finished", episodeID: nil)

    let active = try #require(try h.sessionStore.fetchActiveOfflineSession(accountId: h.accountId))
    #expect(active.id != leftOpen.id)
    let leftOpenID = try #require(leftOpen.id)
    let upload = try #require(try h.localSessionUploadRows(sessionId: leftOpenID).first)
    #expect(upload.payloadCurrentTime == 7_200, "the listening must not take the finish back")
    #expect(upload.payloadAccumulatedDeltaSeconds == 90)
  }

  // MARK: - /play against a row this device pulled earlier

  @Test(arguments: [300.0, 700.0])
  func newerServerObservationWinsInEitherDirection(position: Double) async throws {
    let h = try await OfflinePlaybackHarness()
    let itemRowId = try await h.makeItem(serverItemId: "item-pulled")
    let coordinator = try h.makeCoordinator()
    let engine = makeEngine(h, coordinator: coordinator)

    h.enqueuePullCycle(
      itemID: "item-pulled", serverCurrentTime: 500, serverLastUpdateEpochMillis: 1_000_000_000_000)
    await engine.refresh()
    let pulled = try #require(try h.fetchProgress(itemRowId: itemRowId))
    try #require(pulled.currentTime == 500 && pulled.serverUpdatedAt != nil, "setup: the pull landed with a stamp")

    h.enqueuePlayResponse(itemID: "item-pulled", currentTime: position)
    h.http.enqueue(
      HTTPResponse(
        statusCode: 200, headers: [:],
        body: try JSONSerialization.data(withJSONObject: [
          "id": "row", "libraryItemId": "item-pulled", "currentTime": position, "isFinished": false,
          "lastUpdate": 1_000_000_010_000,
        ])))
    let prepared = try await coordinator.startSession(itemID: "item-pulled", episodeID: nil)

    #expect(prepared.startPosition == position)
    #expect(try h.fetchProgress(itemRowId: itemRowId)?.currentTime == position)
    #expect(try h.fetchProgress(itemRowId: itemRowId)?.serverUpdatedAt == Date(timeIntervalSince1970: 1_000_000_010))
  }

  @Test(arguments: ["older", "equal", "wrongEpisode"])
  func verificationMustBeNewerAndMatchTheIdentity(scenario: String) async throws {
    let h = try await OfflinePlaybackHarness()
    let item = try await h.makeItem(serverItemId: "observed")
    let coordinator = try h.makeCoordinator()
    let engine = makeEngine(h, coordinator: coordinator)
    h.enqueuePullCycle(itemID: "observed", serverCurrentTime: 500, serverLastUpdateEpochMillis: 1_000_000_000_000)
    await engine.refresh()
    h.enqueuePlayResponse(itemID: "observed", currentTime: 800)
    var row: [String: Any] = [
      "id": "row", "libraryItemId": "observed", "currentTime": 800, "isFinished": false,
      "lastUpdate": scenario == "older" ? 999_999_990_000 : 1_000_000_000_000,
    ]
    if scenario == "wrongEpisode" {
      row["episodeId"] = "other"
      row["lastUpdate"] = 1_000_000_010_000
    }
    h.http.enqueue(HTTPResponse(statusCode: 200, headers: [:], body: try JSONSerialization.data(withJSONObject: row)))
    let prepared = try await coordinator.startSession(itemID: "observed", episodeID: nil)
    #expect(prepared.startPosition == 500)
    #expect(try h.fetchProgress(itemRowId: item)?.currentTime == 500)
  }

  @Test func aVerifiedFinishFromAnotherDeviceIsAppliedWithItsPosition() async throws {
    let h = try await OfflinePlaybackHarness()
    let item = try await h.makeItem(serverItemId: "finished-elsewhere")
    let coordinator = try h.makeCoordinator()
    let engine = makeEngine(h, coordinator: coordinator)
    h.enqueuePullCycle(
      itemID: "finished-elsewhere", serverCurrentTime: 500, serverLastUpdateEpochMillis: 1_000_000_000_000)
    await engine.refresh()
    h.enqueuePlayResponse(itemID: "finished-elsewhere", currentTime: 3500)
    let row: [String: Any] = [
      "id": "row", "libraryItemId": "finished-elsewhere", "currentTime": 3500, "isFinished": true,
      "lastUpdate": 1_000_000_010_000,
    ]
    h.http.enqueue(HTTPResponse(statusCode: 200, headers: [:], body: try JSONSerialization.data(withJSONObject: row)))

    _ = try await coordinator.startSession(itemID: "finished-elsewhere", episodeID: nil)

    let progress = try #require(try h.fetchProgress(itemRowId: item))
    #expect(progress.currentTime == 3500)
    #expect(progress.isFinished, "the newer row's finish arrives with its position and stamp")
  }

  @Test func anUnacknowledgedLocalWriteStillBeatsPlaysPositionOverAPulledRow() async throws {
    let h = try await OfflinePlaybackHarness()
    let itemRowId = try await h.makeItem(serverItemId: "item-guarded")
    let coordinator = try h.makeCoordinator()
    let engine = makeEngine(h, coordinator: coordinator)

    h.enqueuePullCycle(
      itemID: "item-guarded", serverCurrentTime: 500, serverLastUpdateEpochMillis: 1_000_000_000_000)
    await engine.refresh()
    try h.outbox.enqueueProgress(
      accountId: h.accountId, entityKey: "item-guarded", podcastEpisodeId: nil, coalescingKey: "item-guarded",
      localSequence: 2, payload: OutboxProgressPayload(currentTime: 500, isFinished: false, accumulatedDeltaSeconds: 0))

    h.enqueuePlayResponse(itemID: "item-guarded", currentTime: 700)
    let prepared = try await coordinator.startSession(itemID: "item-guarded", episodeID: nil)

    #expect(prepared.startPosition == 500)
    #expect(try h.fetchProgress(itemRowId: itemRowId)?.currentTime == 500)
  }

  @Test func closedDownloadStillProtectsUnsentListeningOnStreamingRestart() async throws {
    let h = try await OfflinePlaybackHarness()
    let item = try await h.makeItem(serverItemId: "download")
    let download = try h.completeDownload(itemRowId: item, orderIndex: 0, fileDurationSeconds: 3600)
    let coordinator = try h.makeCoordinator()
    _ = try await coordinator.startSession(itemID: "download", episodeID: nil)
    await coordinator.recordProgressTick(
      itemID: "download", episodeID: nil, currentTime: 900, listenedDelta: 10, isFinished: false, isSeek: false)
    try await coordinator.stopSession()
    await coordinator.waitForDrainCompletion()
    try h.deleteFileOnDisk(downloadId: download)
    h.enqueuePlayResponse(itemID: "download", currentTime: 100)
    let prepared = try await coordinator.startSession(itemID: "download", episodeID: nil)
    #expect(prepared.startPosition == 900)
    #expect(try h.fetchProgress(itemRowId: item)?.currentTime == 900)
    #expect(h.http.requests.count == 1)
  }

  @Test(arguments: [nil, 0, 700] as [Double?])
  func inconclusiveStartKeepsCachedPosition(position: Double?) async throws {
    let h = try await OfflinePlaybackHarness()
    let item = try await h.makeItem(serverItemId: "early")
    try await h.seedLocalProgress(itemRowId: item, currentTime: 500)
    h.enqueuePlayResponse(itemID: "early", currentTime: position, duration: 108_000)
    h.http.enqueue(HTTPResponse(statusCode: 503, headers: [:], body: Data()))
    let prepared = try await h.makeCoordinator().startSession(itemID: "early", episodeID: nil)
    #expect(prepared.startPosition == 500)
    #expect(try h.fetchProgress(itemRowId: item)?.currentTime == 500)
  }

  // MARK: - Helpers

  private func makeEngine(_ h: OfflinePlaybackHarness, coordinator: PlaybackSessionCoordinator) -> SyncEngine {
    let tokenStore = (try? h.makeTokenStore()) ?? InMemoryTokenStore()
    return SyncEngine.make(
      client: ABSClient(server: h.server, httpClient: h.http, tokenStore: tokenStore),
      database: h.database, diagnostics: FakeDiagnosticsRecording(), appLifecycle: FakeAppLifecycle(),
      playback: coordinator, clock: h.clock, randomSource: { 1 }, pageLimit: 100)
  }

  private func makeLocalAllDrainer(_ h: OfflinePlaybackHarness) -> OutboxDrainer {
    let account = try! TokenAccount(
      credentialNamespace: AccountRecord.credentialNamespace(forClientUUID: h.clientUUID), userID: "user_fixture")
    let client = ABSClient(server: h.server, httpClient: h.http, tokenStore: try! h.makeTokenStore())
    return OutboxDrainer(
      outboxStore: h.outbox, database: h.database, absClient: client, account: account, accountId: h.accountId)
  }
}

/// Routes `/api/session/local-all` on the harness's fake transport: acknowledges every id in the
/// batch and keeps the decoded sessions. Any other path fails, so a stray request is visible.
private final class LocalAllRecorder: @unchecked Sendable {
  private let captured = Locked<[[String: Any]]>([])

  static func install(on http: FakeHTTPClient) -> LocalAllRecorder {
    let recorder = LocalAllRecorder()
    http.setHandler { request in
      guard request.url.path == LocalSessionUploadHarness.localAllPath else {
        throw FakeHTTPClientError(message: "unexpected path \(request.url.path)")
      }
      let object = try JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any]
      let sessions = (object?["sessions"] as? [[String: Any]]) ?? []
      recorder.captured.withValue { $0.append(contentsOf: sessions) }
      return makeLocalAllResponse(sessions.compactMap { $0["id"] as? String }.map { (id: $0, success: true) })
    }
    return recorder
  }

  func sessions() -> [[String: Any]] { captured.value }
}
