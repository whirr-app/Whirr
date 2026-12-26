import Foundation
import GRDB
import Persistence
import Testing

@testable import SyncEngine

struct DownloadPlanRecoveryTests {
  private let key = DownloadCoordinatorHarness.itemID

  private func plan(_ harness: DownloadCoordinatorHarness, tracks: Int) async throws {
    harness.enqueueBookItemDetail(audioFiles: (1...tracks).map { ($0, 100 + $0, 100, "audio/mp4", 10.0) })
    try await harness.coordinator.requestDownload(itemID: key)
  }

  @Test func secondInsertFailureLeavesNoPartialBookAndRetryPlansBothTracks() async throws {
    let h = try await DownloadCoordinatorHarness(startSubscriptions: false)
    try await h.database.writeAsync { db in
      try db.execute(
        sql: """
          CREATE TRIGGER cut BEFORE INSERT ON download WHEN (SELECT count(*) FROM download)>0
          BEGIN SELECT RAISE(ABORT,'stop'); END
          """)
    }
    await #expect(throws: DownloadStoreError.self) { try await plan(h, tracks: 2) }
    #expect(try h.fetchDownloads(itemId: h.itemRowId).isEmpty)
    try await h.database.writeAsync { db in try db.execute(sql: "DROP TRIGGER cut") }
    try await plan(h, tracks: 2)
    #expect(try h.fetchDownloads(itemId: h.itemRowId).count == 2)
  }

  @Test(arguments: [true, false])
  func activityCancellationPreservesOnlyFinishedEbook(completed: Bool) async throws {
    let h = try await DownloadCoordinatorHarness(startSubscriptions: false)
    let r = try await h.downloadStore.enqueueAsync(
      accountId: h.accountId, itemId: h.itemRowId, serverFileIno: "20", orderIndex: 0,
      destinationRelativePath: "book.epub", expectedBytes: 100, expectedMimeType: "application/epub+zip",
      fileDurationSeconds: 0, mediaKind: .ebook)
    let id = try #require(r.id)
    try await plan(h, tracks: 1)
    if completed {
      try h.downloadFileStore.completeTransfer(
        downloadId: id, temporaryFileURL: h.makeTempFile(bytes: 100), response: .init(httpStatusCode: 200))
    }
    let path = h.downloadFileStore.rootURL.appendingPathComponent("book.epub").path
    try await h.coordinator.purgeItemDownload(itemID: key, source: .activityCancel)
    #expect(try h.fetchDownloads(itemId: h.itemRowId).compactMap(\.id) == (completed ? [id] : []))
    #expect(FileManager.default.fileExists(atPath: path) == completed)
  }

  @Test func pauseIncludesWaitingTracks() async throws {
    let h = try await DownloadCoordinatorHarness(startSubscriptions: false)
    try await plan(h, tracks: 3)
    try await h.coordinator.pauseItemDownload(itemID: key)
    await h.coordinator.schedule()
    #expect(try h.fetchDownloads(itemId: h.itemRowId).map(\.state) == [.paused, .paused, .paused])
    try await h.coordinator.resumeItemDownload(itemID: key)
    #expect(try h.fetchDownloads(itemId: h.itemRowId).map(\.state) == [.downloading, .downloading, .pending])
  }

  @Test func chapterReplacementPrecedesTheFirstAudioInsert() async throws {
    let h = try await DownloadCoordinatorHarness(startSubscriptions: false)
    let chapters = ItemChapterStore(database: h.database)
    try await chapters.replaceAsync(
      accountId: h.accountId, itemId: h.itemRowId,
      chapters: [
        StoredItemChapter(serverChapterId: 1, position: 0, start: 0, end: 10, title: "Old")
      ])
    try await h.database.writeAsync { db in
      try db.execute(sql: "CREATE TRIGGER cut BEFORE INSERT ON download BEGIN SELECT RAISE(ABORT,'stop'); END")
    }
    await #expect(throws: DownloadStoreError.self) { try await plan(h, tracks: 2) }
    #expect(try chapters.fetch(accountId: h.accountId, itemId: h.itemRowId).isEmpty)
    #expect(try h.fetchDownloads(itemId: h.itemRowId).isEmpty)
    try await h.database.writeAsync { db in try db.execute(sql: "DROP TRIGGER cut") }
    try await plan(h, tracks: 2)
    #expect(try h.fetchDownloads(itemId: h.itemRowId).count == 2)
  }

  @Test func queuedEpisodeAndEbookPauseWithoutOwningTasks() async throws {
    let h = try await DownloadCoordinatorHarness(startSubscriptions: false)
    _ = try await h.seedPodcastEpisode(episodeID: "episode")
    try await plan(h, tracks: 2)
    let podcast = DownloadCoordinatorHarness.podcastItemID
    try await h.coordinator.requestEpisodeDownload(itemID: podcast, episodeID: "episode")
    let ebook = try await h.downloadStore.enqueueAsync(
      accountId: h.accountId, itemId: h.itemRowId, serverFileIno: "20", orderIndex: 0,
      destinationRelativePath: "book.epub", expectedBytes: 100, expectedMimeType: "application/epub+zip",
      fileDurationSeconds: 0, mediaKind: .ebook)
    let id = try #require(ebook.id)
    try await h.coordinator.pauseEpisodeDownload(itemID: podcast, episodeID: "episode")
    try await h.coordinator.pauseEbookDownload(itemID: key)
    #expect(try h.downloadStore.fetch(downloadId: id)?.state == .paused)
    #expect(try h.fetchDownloads(itemId: h.podcastItemRowId).first?.state == .paused)
    #expect(h.backgroundTransferring.calls.count == 2)
  }

  @Test func activityCancellationRemovesAudioOnlyBook() async throws {
    let h = try await DownloadCoordinatorHarness(startSubscriptions: false)
    try await plan(h, tracks: 3)
    try await h.coordinator.purgeItemDownload(itemID: key, source: .activityCancel)
    #expect(try h.fetchDownloads(itemId: h.itemRowId).isEmpty)
  }

  @Test func pausingAHeldTrackDoesNotSuspendTwice() async throws {
    let h = try await DownloadCoordinatorHarness(startSubscriptions: false)
    try await plan(h, tracks: 1)
    let id = try #require(try h.fetchDownloads(itemId: h.itemRowId).first?.id)
    h.networkConditions.isConstrainedOrCellular = true
    await h.coordinator.schedule()
    try await h.coordinator.pauseItemDownload(itemID: key)
    h.networkConditions.isConstrainedOrCellular = false
    try await h.coordinator.resumeItemDownload(itemID: key)
    let calls = h.backgroundTransferring.calls
    #expect(calls.filter { $0 == .pause(identity: .abs(rowID: id)) }.count == 1)
    #expect(calls.filter { $0 == .resume(identity: .abs(rowID: id)) }.count == 1)
  }

  @Test func activityCancellationKeepingEbookStillRemovesSupplements() async throws {
    let h = try await DownloadCoordinatorHarness(startSubscriptions: false)
    let ebook = try await h.downloadStore.enqueueAsync(
      accountId: h.accountId, itemId: h.itemRowId, serverFileIno: "20", orderIndex: 0,
      destinationRelativePath: "book.epub", expectedBytes: 100, expectedMimeType: "application/epub+zip",
      fileDurationSeconds: 0, mediaKind: .ebook)
    let ebookID = try #require(ebook.id)
    try await plan(h, tracks: 1)
    try h.downloadFileStore.completeTransfer(
      downloadId: ebookID, temporaryFileURL: h.makeTempFile(bytes: 100), response: .init(httpStatusCode: 200))
    _ = try await h.downloadStore.enqueueAsync(
      accountId: h.accountId, itemId: h.itemRowId, serverFileIno: "30", orderIndex: 0,
      destinationRelativePath: "book.pdf", expectedBytes: 100, expectedMimeType: "application/pdf",
      fileDurationSeconds: 0, mediaKind: .supplement)
    try await h.coordinator.purgeItemDownload(itemID: key, source: .activityCancel)
    #expect(try h.fetchDownloads(itemId: h.itemRowId).compactMap(\.id) == [ebookID])
  }
}
