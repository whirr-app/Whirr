import Foundation
import GRDB
import Persistence
import Testing

@testable import SyncEngine

/// Run via Scripts/performance/downloads. No clocks or performance thresholds in normal CI.
@Suite struct DownloadBaselineTests {
  @Test(.enabled(if: ProcessInfo.processInfo.environment["WHIRR_DL_CORE"] == "1"))
  func scheduler() async throws {
    let sizes = [0, 100, 1000, 5000, 10000, 50000]
    let scenarios = sizes.map { ($0, 8, false) } + [(0, 100, false), (1000, 8, true), (5000, 8, true)]
    for (history, count, rssHistory) in scenarios {
      for rss in [false, true] {
        let h = try await DownloadCoordinatorHarness(startSubscriptions: false)
        if rssHistory {
          try await seedRSSHistory(h, count: history)
        } else {
          try await seedHistory(h, count: history)
        }
        let ids = try await seedQueue(h, rss: rss, count: count)
        await h.coordinator.schedule()
        try #require(h.backgroundTransferring.enqueuedRequests.count == 2)
        let suffix = rssHistory ? "-rss-history" : (count == 100 ? "-bulk" : "")
        let source = (rss ? "rss" : "abs") + suffix
        for trial in 0...5 {
          let start = DispatchTime.now()
          await h.coordinator.schedule()
          report(source, history, "full", trial, start)
        }
        for (index, id) in ids.enumerated() {
          try await finish(h, id: id, source: source, history: history, index: index, refill: index + 2 < count)
          try #require(h.backgroundTransferring.enqueuedRequests.count == min(count, index + 3))
        }
        let completed =
          rss
          ? try h.rssDownloadStore.fetchAll().filter { $0.state == .completed }.count
          : try h.downloadStore.fetchAll().filter { $0.state == .completed }.count
        try #require(completed == count + (rss == rssHistory ? history : 0))
      }
    }
  }

  private func seedHistory(_ h: DownloadCoordinatorHarness, count: Int) async throws {
    try await h.database.writeAsync { db in
      for i in 0..<count {
        var row = DownloadRecord(
          accountId: h.accountId, itemId: h.itemRowId, podcastEpisodeId: nil,
          serverFileIno: "old-\(i)", orderIndex: i + 100, destinationRelativePath: "old/\(i).mp3",
          expectedBytes: 4096, expectedMimeType: "audio/mpeg", fileDurationSeconds: 1,
          receivedBytes: 4096, state: .completed)
        try row.insert(db)
      }
    }
  }

  private func seedRSSHistory(_ h: DownloadCoordinatorHarness, count: Int) async throws {
    let feed = try await h.seedRSSEpisode(feedID: 999).feedID
    let date = Date()
    try await h.database.writeAsync { db in
      for i in 0..<count {
        var episode = RSSEpisodeRecord(
          feedId: feed, identityKey: "old-\(i)",
          enclosureURL: "https://media.example.test/old-\(i).mp3", lastSeenGeneration: 1)
        try episode.insert(db)
        var row = RSSDownloadRecord(
          episodeId: episode.id!, state: .completed, relativePath: "old/\(i).mp3",
          expectedBytes: 4096, actualBytes: 4096, decidedStamp: date, createdAt: date, updatedAt: date)
        try row.insert(db)
      }
    }
  }

  private func seedQueue(_ h: DownloadCoordinatorHarness, rss: Bool, count: Int) async throws -> [TransferIdentity] {
    var ids: [TransferIdentity] = []
    for i in 0..<count {
      if rss {
        let row = try await h.seedRSSDownload(feedID: Int64(i + 1), episodeKey: "episode-\(i)", bytes: 4096)
        ids.append(.rss(rowID: try #require(row.id)))
      } else {
        let row = try h.downloadStore.enqueue(
          accountId: h.accountId, itemId: h.itemRowId, serverFileIno: "file-\(i)", orderIndex: i,
          destinationRelativePath: "new/\(i).mp3", expectedBytes: 4096,
          expectedMimeType: "audio/mpeg", fileDurationSeconds: 1)
        ids.append(.abs(rowID: try #require(row.id)))
      }
    }
    return ids
  }

  private func finish(
    _ h: DownloadCoordinatorHarness, id: TransferIdentity, source: String, history: Int, index: Int, refill: Bool
  )
    async throws
  {
    let file = try h.makeTempFile(bytes: 4096)
    let progress = DispatchTime.now()
    await h.coordinator.handleTransferEvent(.progress(identity: id, receivedBytes: 2048, expectedBytes: 4096))
    report(source, history, "progress", index, progress)
    switch id {
    case .abs(let row): try #require(try h.downloadStore.fetch(downloadId: row)?.receivedBytes == 2048)
    case .rss(let row): try #require(try h.rssDownloadStore.fetch(downloadId: row)?.actualBytes == 2048)
    }
    let start = DispatchTime.now()
    await h.coordinator.handleTransferEvent(
      .finished(
        identity: id, temporaryFileURL: file,
        response: .init(httpStatusCode: 200, mimeType: "audio/mpeg", contentLength: 4096)))
    report(source, history, refill ? "refill" : "drain", index, start)
  }

  private func report(_ source: String, _ history: Int, _ phase: String, _ trial: Int, _ start: DispatchTime) {
    let ns = DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds
    print("DLCORE \(source) \(history) \(phase) \(trial) \(ns)")
  }
}
