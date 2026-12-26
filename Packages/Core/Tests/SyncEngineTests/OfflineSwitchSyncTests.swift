import Foundation
import GRDB
import Persistence
import TestSupport
import Testing

@testable import SyncEngine

@Suite struct OfflineSwitchSyncTests {
  private func startBook(_ h: OfflinePlaybackHarness, server: SwitchServer) async throws -> PlaybackSessionCoordinator {
    _ = try await h.makeItem(serverItemId: "book")
    h.enqueuePlayResponse(itemID: "book", id: "stream")
    let coordinator = try h.makeCoordinator()
    _ = try await coordinator.startSession(itemID: "book", episodeID: nil)
    await coordinator.recordProgressTick(
      itemID: "book", episodeID: nil, currentTime: 42, listenedDelta: 5, isFinished: false, isSeek: false)
    h.http.setHandler { try await server.send($0) }
    return coordinator
  }

  @Test func stoppedStreamRejectsLateTickBeforeCloseReturns() async throws {
    let h = try await OfflinePlaybackHarness()
    let server = SwitchServer(holding: "close")
    let coordinator = try await startBook(h, server: server)
    try await coordinator.stopSession()
    await server.gate.waitUntilParked()
    await coordinator.recordProgressTick(
      itemID: "book", episodeID: nil, currentTime: 999, listenedDelta: 10, isFinished: false, isSeek: false)
    server.gate.release()
    await coordinator.waitForDrainCompletion()
    let book = try h.itemRowId(serverItemId: "book")
    #expect(try h.fetchProgress(itemRowId: book)?.currentTime == 42)
    #expect(server.listened.value == 5)
  }

  /// A switch straggler saves its position only. It must never queue a sync behind the close.
  @Test(arguments: ["sync", "close", "acknowledged"])
  func displacedTickKeepsPositionWithoutReopeningTheStream(_ timing: String) async throws {
    let h = try await OfflinePlaybackHarness()
    let held = timing != "acknowledged"
    let server = SwitchServer(holding: held ? timing : "")
    let coordinator = try await startBook(h, server: server)
    let other = try await h.makeItem(serverItemId: "other")
    try h.completeDownload(itemRowId: other, orderIndex: 0, fileDurationSeconds: 600)
    _ = try await coordinator.startSession(itemID: "other", episodeID: nil)
    if held { await server.gate.waitUntilParked() } else { await coordinator.waitForDrainCompletion() }

    await coordinator.recordProgressTick(
      itemID: "book", episodeID: nil, currentTime: 45, listenedDelta: 3, isFinished: false, isSeek: false)
    server.gate.release()
    await coordinator.waitForDrainCompletion()
    await coordinator.notifyImmediateSyncTrigger(.catchUp)

    #expect(server.listened.value == 5)
    #expect(server.position.value == 45)
    #expect(h.http.requests.filter { $0.url.path.hasSuffix("/close") }.count == 1)
    #expect(try h.sessionStore.fetchActiveOfflineSession(accountId: h.accountId)?.listenedDeltaSeconds == 0)
    #expect(try h.database.read { db in try OutboxOperationRecord.fetchCount(db) } == 0)
  }

  /// Stop returns once the close is durable. A caller about to hand the title to the Watch, or to
  /// write a finish that must follow the close, waits for delivery with a catch-up.
  @Test func catchUpAfterStopWaitsForTheStalledClose() async throws {
    let h = try await OfflinePlaybackHarness()
    let server = SwitchServer(holding: "close")
    let coordinator = try await startBook(h, server: server)
    await coordinator.notifyImmediateSyncTrigger(.closing)
    try await coordinator.stopSession()
    await server.gate.waitUntilParked()

    let closedWhenCaughtUp = Locked<Bool?>(nil)
    let caughtUp = Task {
      await coordinator.notifyImmediateSyncTrigger(.catchUp)
      closedWhenCaughtUp.value = server.closed.value
    }
    await TestSupport.awaitQuiescence(
      "the catch-up to stay parked behind the held close", of: { "\(String(describing: closedWhenCaughtUp.value))" })
    server.gate.release()
    await caughtUp.value

    #expect(closedWhenCaughtUp.value == true)
  }

  /// The tail's body-less close landed but its upload did not, so the relaunch probe's 404 is
  /// expected. It frees the stream slot and must not discard the listening still to upload.
  @Test func launchProbeKeepsAQueuedTailUpload() async throws {
    let h = try await OfflinePlaybackHarness()
    let server = SwitchServer()
    let first = try await startBook(h, server: server)
    h.clock.advance(by: 180)
    server.failUpload.value = true
    await first.notifyImmediateSyncTrigger(.catchUp)
    #expect(server.closed.value)
    #expect(server.listened.value == 0)

    let relaunched = try h.makeFreshCoordinatorForRelaunch()
    await relaunched.recoverOpenSessions()
    await relaunched.onlineRecovery?.value

    let book = try h.itemRowId(serverItemId: "book")
    #expect(h.http.requests.contains { $0.url.path == "/api/session/stream" })
    #expect(try h.sessionStore.fetchActiveSession(accountId: h.accountId) == nil)
    #expect(try h.sessionStore.hasUnacknowledgedSessionWrite(accountId: h.accountId, itemId: book))
    #expect(try await h.sessionStore.hasUnacknowledgedSessionWriteAsync(accountId: h.accountId, itemId: book))
    #expect(
      try MediaProgressDAO(database: h.database).pendingAudioReachedAt(
        accountId: h.accountId, identity: .item(itemId: book)) != nil)

    server.failUpload.value = false
    h.clock.advance(by: 3600)
    await relaunched.notifyImmediateSyncTrigger(.catchUp)

    #expect(server.listened.value == 5)
    #expect(server.position.value == 42)
    #expect(h.http.requests.filter { $0.url.path.hasSuffix("/close") }.count == 1)
    #expect(h.http.requests.filter { $0.url.path.hasSuffix("/local-all") }.count == 2)
    #expect(try h.database.read { db in try OutboxOperationRecord.fetchCount(db) } == 0)
  }
}
