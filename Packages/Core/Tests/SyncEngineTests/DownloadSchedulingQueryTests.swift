import Foundation
import GRDB
import Persistence
import Testing

@testable import SyncEngine

@Suite struct DownloadSchedulingQueryTests {
  @Test func completedHistoryIsNeverDecodedForSlotAdmission() async throws {
    let h = try await DownloadCoordinatorHarness(startSubscriptions: false)
    _ = try enqueue(h, file: "old")
    _ = try await h.seedRSSDownload(feedID: 1)
    // An unknown request source makes a completed row undecodable. Neither queue should
    // depend on decoding historical metadata to see valid pending work.
    try await h.database.writeAsync { db in
      try db.execute(sql: "UPDATE download SET state = 'completed', requestSource = 'unknown'")
      try db.execute(sql: "UPDATE rssDownload SET state = 'completed', requestSource = 'unknown'")
    }
    let abs = try #require(try enqueue(h, file: "next").id)
    let episode = try await h.seedRSSDownload(feedID: 2)
    let rss = try #require(episode.id)
    await h.coordinator.schedule()
    #expect(try h.downloadStore.fetch(downloadId: abs)?.state == .downloading)
    #expect(try h.rssDownloadStore.fetch(downloadId: rss)?.state == .downloading)
    #expect(h.backgroundTransferring.enqueuedRequests.count == 2)
  }

  @Test func heldTransfersReclaimBothSlotsBeforeNewWork() async throws {
    let h = try await DownloadCoordinatorHarness(startSubscriptions: false)
    let abs = try #require(try enqueue(h, file: "active").id)
    let episode = try await h.seedRSSDownload()
    let rss = try #require(episode.id)
    await h.coordinator.schedule()

    h.networkConditions.isConstrainedOrCellular = true
    await h.coordinator.schedule()
    #expect(try h.downloadStore.fetch(downloadId: abs)?.holdReason == .waitingForWiFi)
    #expect(try h.rssDownloadStore.fetch(downloadId: rss)?.holdReason == .waitingForWiFi)

    let next = try #require(try enqueue(h, file: "next").id)
    h.networkConditions.isConstrainedOrCellular = false
    await h.coordinator.schedule()
    #expect(try h.downloadStore.fetch(downloadId: abs)?.state == .downloading)
    #expect(try h.rssDownloadStore.fetch(downloadId: rss)?.state == .downloading)
    #expect(try h.downloadStore.fetch(downloadId: next)?.state == .pending)
    #expect(h.backgroundTransferring.enqueuedRequests.count == 2)
  }

  private func enqueue(_ h: DownloadCoordinatorHarness, file: String) throws -> DownloadRecord {
    try h.downloadStore.enqueue(
      accountId: h.accountId, itemId: h.itemRowId, serverFileIno: file, orderIndex: 0,
      destinationRelativePath: "\(file).mp3", expectedBytes: 50, expectedMimeType: "audio/mpeg",
      fileDurationSeconds: 1)
  }
}
