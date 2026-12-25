import Foundation
import Persistence
import Testing

@testable import SyncEngine

/// The podcasts-only graph composes `DownloadCoordinator` with no Audiobookshelf account and no
/// `ABSClient`. RSS rows are device-owned and must plan, start, retry, and obey the network and
/// disk policy exactly as they do with an account, while every Audiobookshelf operation still
/// needs the account and client it has always needed.
@Suite struct DownloadCoordinatorWithoutAccountTests {

  @Test func planningAnRSSEpisodeWithNoAccountCreatesAndStartsTheRow() async throws {
    let harness = try await DownloadCoordinatorHarness(startSubscriptions: false)
    let seeded = try await harness.seedRSSEpisode(feedID: 301, episodeKey: "no-account-episode")
    let coordinator = try harness.makeAccountFreeCoordinator()

    try await coordinator.requestEpisodeDownload(
      itemID: "rss:\(seeded.feedID)", episodeID: seeded.episodeKey)

    let rows = try harness.rssDownloadStore.fetchAll()
    let row = try #require(rows.first)
    #expect(rows.count == 1)
    #expect(row.origin == .manual)
    #expect(row.state == .downloading, "planning's trailing pass starts the RSS row")
    #expect(enqueuedIdentities(harness) == [.rss(rowID: try #require(row.id))])
    #expect(try harness.downloadStore.fetchAll().isEmpty)
  }

  @Test func aDueAutomaticRetryStartsAFailedRSSRowWithNoAccount() async throws {
    let harness = try await DownloadCoordinatorHarness(startSubscriptions: false)
    let row = try await harness.seedRSSDownload(feedID: 302, episodeKey: "retry", bytes: 10)
    let downloadID = try #require(row.id)
    try await harness.database.writeAsync { db in
      try db.execute(
        sql: "UPDATE rssDownload SET origin = ? WHERE id = ?",
        arguments: [DownloadOrigin.automatic.rawValue, downloadID])
    }
    let coordinator = try harness.makeAccountFreeCoordinator()
    await coordinator.schedule()
    #expect(enqueuedIdentities(harness) == [.rss(rowID: downloadID)])

    await coordinator.handleTransferEvent(
      .failed(
        identity: .rss(rowID: downloadID), errorDomain: NSURLErrorDomain,
        errorCode: NSURLErrorTimedOut))
    let failed = try #require(try harness.rssDownloadStore.fetch(downloadId: downloadID))
    #expect(failed.state == .failed)
    #expect(failed.autoRetryNotBefore == harness.clock.value.addingTimeInterval(600))

    harness.clock.withValue { $0 = $0.addingTimeInterval(600) }
    await coordinator.schedule()

    let retried = try #require(try harness.rssDownloadStore.fetch(downloadId: downloadID))
    #expect(retried.state == .downloading, "the requeue cleared the failure marker")
    #expect(retried.autoRetryCount == 1)
    #expect(enqueuedIdentities(harness) == [.rss(rowID: downloadID), .rss(rowID: downloadID)])
  }

  @Test func perRowLowDiskHoldsAnRSSRowBackWithNoAccount() async throws {
    let harness = try await DownloadCoordinatorHarness(startSubscriptions: false)
    let row = try await harness.seedRSSDownload(feedID: 303, episodeKey: "low-disk", bytes: 1_000)
    let downloadID = try #require(row.id)
    let coordinator = try harness.makeAccountFreeCoordinator()
    harness.freeSpaceReporting.availableCapacityBytesValue = 0

    await coordinator.schedule()

    #expect(try harness.rssDownloadStore.fetch(downloadId: downloadID)?.state == .pending)
    #expect(harness.backgroundTransferring.enqueuedRequests.isEmpty)
    #expect(await coordinator.isQueuePausedForLowDisk())

    harness.freeSpaceReporting.availableCapacityBytesValue = .max
    await coordinator.schedule()

    #expect(try harness.rssDownloadStore.fetch(downloadId: downloadID)?.state == .downloading)
    #expect(harness.backgroundTransferring.enqueuedRequests.count == 1)
  }

  @Test func theCellularPolicyHoldsAnRSSRowBackWithNoAccount() async throws {
    let harness = try await DownloadCoordinatorHarness(startSubscriptions: false)
    let row = try await harness.seedRSSDownload(feedID: 304, episodeKey: "cellular", bytes: 100)
    let downloadID = try #require(row.id)
    let coordinator = try harness.makeAccountFreeCoordinator()
    harness.networkConditions.isConstrainedOrCellular = true

    await coordinator.schedule()

    let held = try #require(try harness.rssDownloadStore.fetch(downloadId: downloadID))
    #expect(held.state == .pending)
    #expect(held.holdReason == .waitingForWiFi)
    #expect(harness.backgroundTransferring.enqueuedRequests.isEmpty)

    await harness.downloadPreferences.setAllowCellular(true)
    await coordinator.schedule()

    #expect(try harness.rssDownloadStore.fetch(downloadId: downloadID)?.state == .downloading)
    #expect(harness.backgroundTransferring.enqueuedRequests.count == 1)
  }

  @Test func theSharedSlotBudgetStillCapsRSSRowsWithNoAccount() async throws {
    let harness = try await DownloadCoordinatorHarness(startSubscriptions: false)
    for index in 0..<3 {
      _ = try await harness.seedRSSDownload(
        feedID: Int64(310 + index), episodeKey: "slot-\(index)", bytes: 10)
    }
    let coordinator = try harness.makeAccountFreeCoordinator()

    await coordinator.schedule()

    let rows = try harness.rssDownloadStore.fetchAll()
    #expect(rows.filter { $0.state == .downloading }.count == DownloadCoordinator.maxConcurrentTransfers)
    #expect(rows.filter { $0.state == .pending }.count == 1)
    #expect(
      harness.backgroundTransferring.enqueuedRequests.count
        == DownloadCoordinator.maxConcurrentTransfers)
  }

  @Test func anAudiobookshelfPlanWithoutAClientFailsNotAuthenticated() async throws {
    let harness = try await DownloadCoordinatorHarness(startSubscriptions: false)
    let coordinator = harness.makeClientlessCoordinator()

    await #expect(throws: DownloadPlanningError.notAuthenticated) {
      try await coordinator.requestDownload(itemID: DownloadCoordinatorHarness.itemID)
    }

    #expect(try harness.downloadStore.fetchAll().isEmpty)
    #expect(harness.backgroundTransferring.enqueuedRequests.isEmpty)
  }

  @Test func anAudiobookshelfRowWithoutAClientStaysPendingLikeAMissingToken() async throws {
    let harness = try await DownloadCoordinatorHarness(startSubscriptions: false)
    let row = try await harness.database.writeAsync { db -> DownloadRecord in
      var row = DownloadRecord(
        accountId: harness.accountId, itemId: harness.itemRowId, serverFileIno: "100",
        orderIndex: 0, destinationRelativePath: "clientless.m4b", expectedBytes: 10,
        expectedMimeType: "audio/mp4", fileDurationSeconds: 1)
      try row.insert(db)
      return row
    }
    let downloadID = try #require(row.id)
    let coordinator = harness.makeClientlessCoordinator()

    await coordinator.schedule()

    #expect(try harness.downloadStore.fetch(downloadId: downloadID)?.state == .pending)
    #expect(harness.backgroundTransferring.enqueuedRequests.isEmpty)
  }

  @Test func aPendingAudiobookshelfRowIsNeverStartedWithoutAnAccount() async throws {
    let harness = try await DownloadCoordinatorHarness(startSubscriptions: false)
    let (coordinator, absDownloadID) = try harness.makeAccountFreeCoordinatorKeepingPendingABSRow()
    let rssRow = try await harness.seedRSSDownload(feedID: 320, episodeKey: "with-abs", bytes: 10)
    let rssDownloadID = try #require(rssRow.id)

    await coordinator.schedule()

    #expect(try harness.downloadStore.fetch(downloadId: absDownloadID)?.state == .pending)
    #expect(try harness.rssDownloadStore.fetch(downloadId: rssDownloadID)?.state == .downloading)
    #expect(enqueuedIdentities(harness) == [.rss(rowID: rssDownloadID)])
  }

  private func enqueuedIdentities(_ harness: DownloadCoordinatorHarness) -> [TransferIdentity] {
    harness.backgroundTransferring.calls.compactMap { call -> TransferIdentity? in
      guard case .enqueue(let identity, _, _, _) = call else { return nil }
      return identity
    }
  }
}
