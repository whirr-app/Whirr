import Foundation
import GRDB
import TestSupport
import Testing

@testable import Persistence

@Suite("Download activity projection")
struct DownloadActivityReadingTests {
  // MARK: - Audiobooks

  @Test("a book is one entry summed over its audio tracks, completed ones included")
  func aBookSumsItsAudioTracks() async throws {
    let fixture = try await Fixture.make()
    let item = try await fixture.insertItem("book-1", title: "Dune", author: "Frank Herbert")
    try await fixture.insertDownload(item: item, ino: "a", state: .completed, received: 1000)
    try await fixture.insertDownload(item: item, ino: "b", state: .downloading, received: 250)
    try await fixture.insertDownload(item: item, ino: "c", state: .pending, received: 0)
    // Neither the EPUB nor the PDF counts towards the book's transfer.
    try await fixture.insertDownload(
      item: item, ino: "epub", state: .downloading, received: 10, mediaKind: .ebook)
    try await fixture.insertDownload(
      item: item, ino: "pdf", state: .pending, received: 0, mediaKind: .supplement)

    let entries = try await fixture.reading.currentDownloadActivity()

    let entry = try #require(entries.only)
    #expect(entry.kind == .audiobook)
    #expect(entry.itemID == "book-1")
    #expect(entry.episodeID == nil)
    #expect(entry.title == "Dune")
    #expect(entry.subtitle == "Frank Herbert")
    #expect(entry.receivedBytes == 1250)
    #expect(entry.expectedBytes == 3000)
    #expect(entry.status == .downloading(progressFraction: 1250.0 / 3000.0))
    #expect(entry.source == nil, "a book downloaded by hand carries no source")
  }

  @Test("finished, removing and ebook-only items are not in flight")
  func onlyUnfinishedAudioIsInFlight() async throws {
    let fixture = try await Fixture.make()
    let done = try await fixture.insertItem("done")
    try await fixture.insertDownload(item: done, ino: "a", state: .completed, received: 1000)
    let removing = try await fixture.insertItem("removing")
    try await fixture.insertDownload(item: removing, ino: "a", state: .deleting, received: 0)
    let ebookOnly = try await fixture.insertItem("ebook-only")
    try await fixture.insertDownload(
      item: ebookOnly, ino: "epub", state: .downloading, received: 10, mediaKind: .ebook)
    let finishedBookWithPDFPending = try await fixture.insertItem("pdf-pending")
    try await fixture.insertDownload(
      item: finishedBookWithPDFPending, ino: "a", state: .completed, received: 1000)
    try await fixture.insertDownload(
      item: finishedBookWithPDFPending, ino: "pdf", state: .pending, received: 0,
      mediaKind: .supplement)

    #expect(try await fixture.reading.currentDownloadActivity().isEmpty)
  }

  @Test("a waiting or paused book stays in the list with its state")
  func heldBooksKeepTheirState() async throws {
    let fixture = try await Fixture.make()
    let waiting = try await fixture.insertItem("waiting")
    try await fixture.insertDownload(
      item: waiting, ino: "a", state: .pending, received: 0, holdReason: .waitingForWiFi)
    let paused = try await fixture.insertItem("paused")
    try await fixture.insertDownload(item: paused, ino: "a", state: .paused, received: 500)

    let byItem = Dictionary(
      uniqueKeysWithValues: try await fixture.reading.currentDownloadActivity().map { ($0.itemID, $0) })

    #expect(byItem["waiting"]?.status == .waitingForWiFi)
    #expect(byItem["paused"]?.status == .paused)
    #expect(byItem["paused"]?.receivedBytes == 500)
  }

  // MARK: - Episodes

  @Test("an Audiobookshelf episode is its own entry under its show")
  func anAudiobookshelfEpisodeIsItsOwnEntry() async throws {
    let fixture = try await Fixture.make()
    let show = try await fixture.insertItem("show-1", title: "The Show", mediaKind: "podcast")
    let episode = try await PersistenceFixtures.insertEpisode(
      fixture.database, accountId: fixture.accountID, itemId: show, serverEpisodeId: "ep-9",
      title: "Episode Nine")
    try await fixture.insertDownload(
      item: show, episode: episode, ino: "a", state: .downloading, received: 400,
      origin: .automatic)

    let entry = try #require(try await fixture.reading.currentDownloadActivity().only)

    #expect(entry.kind == .episode)
    #expect(entry.itemID == "show-1")
    #expect(entry.episodeID == "ep-9")
    #expect(entry.title == "Episode Nine")
    #expect(entry.subtitle == "The Show")
    #expect(entry.receivedBytes == 400)
    #expect(entry.expectedBytes == 1000)
    #expect(entry.source == .newEpisode, "an automatic-origin row came from new-episode download")
  }

  @Test("a native episode carries its feed, its artwork and an unknown size")
  func aNativeEpisodeCarriesItsFeed() async throws {
    let fixture = try await Fixture.make()
    let native = try await fixture.insertRSSEpisode(
      "native", feedTitle: "Native Feed", episodeTitle: "Native One", declaredBytes: nil,
      artworkURL: URL(string: "https://example.com/art.jpg"))
    try await fixture.database.writeAsync { db in
      try db.execute(
        sql: "UPDATE rssDownload SET state = 'downloading', actualBytes = 2048 WHERE id = ?",
        arguments: [native.downloadID])
    }

    let entry = try #require(try await fixture.reading.currentDownloadActivity().only)

    #expect(entry.kind == .episode)
    #expect(entry.itemID == PodcastSourceIdentity.rss(feedId: native.feedID)?.itemId)
    #expect(entry.episodeID == "native")
    #expect(entry.title == "Native One")
    #expect(entry.subtitle == "Native Feed")
    #expect(entry.artworkURL == URL(string: "https://example.com/art.jpg"))
    #expect(
      entry.artworkFeedURL == URL(string: "https://example.com/native.xml"),
      "a native cover is keyed by its feed")
    #expect(entry.receivedBytes == 2048)
    #expect(entry.expectedBytes == nil, "a feed that declared no length has no total yet")
    #expect(entry.status == .downloading(progressFraction: 0))
  }

  @Test("native holds map onto the shared states")
  func nativeHoldsMapOntoSharedStates() async throws {
    let fixture = try await Fixture.make()
    let wifi = try await fixture.insertRSSEpisode("wifi")
    let credentials = try await fixture.insertRSSEpisode("credentials")
    let failed = try await fixture.insertRSSEpisode("failed")
    let done = try await fixture.insertRSSEpisode("done")
    try await fixture.database.writeAsync { db in
      try db.execute(
        sql: "UPDATE rssDownload SET holdReason = 'waitingForWiFi' WHERE id = ?",
        arguments: [wifi.downloadID])
      try db.execute(
        sql: "UPDATE rssDownload SET state = 'pausedAuth', holdReason = 'feedCredentials' WHERE id = ?",
        arguments: [credentials.downloadID])
      try db.execute(
        sql: "UPDATE rssDownload SET state = 'failed', errorCode = 'transport' WHERE id = ?",
        arguments: [failed.downloadID])
      try db.execute(
        sql: "UPDATE rssDownload SET state = 'completed' WHERE id = ?", arguments: [done.downloadID])
    }

    let byEpisode = Dictionary(
      uniqueKeysWithValues: try await fixture.reading.currentDownloadActivity().map {
        ($0.episodeID ?? "", $0.status)
      })

    #expect(byEpisode["wifi"] == .waitingForWiFi)
    #expect(byEpisode["credentials"] == .pausedAuth)
    #expect(byEpisode["failed"] == .failed(category: .transport))
    #expect(byEpisode["done"] == nil)
  }

  @Test("a failed row with a scheduled retry reports it, for both origins")
  func failedRowsReportAScheduledRetry() async throws {
    let fixture = try await Fixture.make()
    let armedBook = try await fixture.insertItem("armed-book")
    let armedID = try await fixture.insertDownload(
      item: armedBook, ino: "a", state: .failed, received: 0)
    let mixedBook = try await fixture.insertItem("mixed-book")
    let mixedArmedID = try await fixture.insertDownload(
      item: mixedBook, ino: "a", state: .failed, received: 0)
    try await fixture.insertDownload(item: mixedBook, ino: "b", state: .failed, received: 0)
    let armedRSS = try await fixture.insertRSSEpisode("rss-armed")
    let unarmedRSS = try await fixture.insertRSSEpisode("rss-unarmed")
    try await fixture.database.writeAsync { db in
      for id in [armedID, mixedArmedID] {
        try db.execute(
          sql: "UPDATE download SET autoRetryNotBefore = ? WHERE id = ?",
          arguments: [Date(timeIntervalSince1970: 1_000), id])
      }
      try db.execute(
        sql: "UPDATE rssDownload SET state = 'failed', errorCode = 'transport' WHERE id IN (?, ?)",
        arguments: [armedRSS.downloadID, unarmedRSS.downloadID])
      try db.execute(
        sql: "UPDATE rssDownload SET autoRetryNotBefore = ? WHERE id = ?",
        arguments: [Date(timeIntervalSince1970: 1_000), armedRSS.downloadID])
    }

    let entries = try await fixture.reading.currentDownloadActivity()
    let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.itemID + "/" + ($0.episodeID ?? ""), $0.status) })

    #expect(byID["armed-book/"] == .failed(category: .unknown, retryScheduled: true))
    #expect(byID["mixed-book/"] == .failed(category: .unknown, retryScheduled: false))
    let rssIDs = entries.filter { $0.episodeID != nil }
    let armed = try #require(rssIDs.first { $0.episodeID == "rss-armed" })
    let unarmed = try #require(rssIDs.first { $0.episodeID == "rss-unarmed" })
    #expect(armed.status == .failed(category: .transport, retryScheduled: true))
    #expect(unarmed.status == .failed(category: .transport, retryScheduled: false))
  }

  // MARK: - Source

  @Test("the source stamped when a row is created reaches the entry")
  func theStampedSourceReachesTheEntry() async throws {
    let fixture = try await Fixture.make()
    let book = try await fixture.insertItem("queued-book")
    _ = try await fixture.store.enqueueAsync(
      accountId: fixture.accountID, itemId: book, serverFileIno: "a", orderIndex: 0,
      destinationRelativePath: "queued-book/a.m4b", expectedBytes: 1000,
      expectedMimeType: "audio/mp4", fileDurationSeconds: 60, requestSource: .upNext)
    let native = try await fixture.insertRSSEpisode("listed", requestSource: .smartList)

    let entries = try await fixture.reading.currentDownloadActivity()

    #expect(entries.first { $0.itemID == "queued-book" }?.source == .upNext)
    #expect(entries.first { $0.episodeID == "listed" }?.source == .smartList)
    #expect(try await fixture.rssStore.fetchAsync(downloadId: native.downloadID)?.requestSource == .smartList)
  }

  @Test("the first requester keeps the source when a second one asks again")
  func theFirstRequesterKeepsTheSource() async throws {
    let fixture = try await Fixture.make()
    let native = try await fixture.insertRSSEpisode("twice", requestSource: .pinnedList)
    let episodeID = try #require(
      try await fixture.rssStore.fetchAsync(downloadId: native.downloadID)?.episodeId)

    let again = try await fixture.rssStore.claimOrCreateAsync(
      episodeId: episodeID, requestSource: .upNext)

    #expect(again.id == native.downloadID)
    #expect(again.requestSource == .pinnedList)
  }

  @Test("v108 adds an empty request source to both download tables")
  func v108AddsAnEmptyRequestSource() throws {
    var configuration = Configuration()
    configuration.prepareDatabase { db in SchemaV1.registerSearchFunctions(db) }
    let queue = try DatabaseQueue(configuration: configuration)
    try SchemaV1.migrator().migrate(queue, upTo: "v107")
    try queue.write { db in
      let accountID = try PersistenceFixtures.insertAccount(in: db)
      var library = LibraryRecord(
        accountId: accountID, serverLibraryId: "lib-1", mediaType: "book", name: "Library")
      try library.insert(db)
      let itemID = try PersistenceFixtures.insertItem(
        ItemRecord(
          accountId: accountID, libraryId: library.id!, serverItemId: "item-1", mediaKind: "book",
          title: "Title", sortTitle: "title"),
        inOlderSchema: db)
      try db.execute(
        sql: """
          INSERT INTO download (accountId, itemId, serverFileIno, orderIndex,
            destinationRelativePath, expectedBytes, expectedMimeType, fileDurationSeconds,
            receivedBytes, state, origin, mediaKind)
          VALUES (?, ?, 'a', 0, 'p', 10, 'audio/mp4', 1, 0, 'pending', 'manual', 'audio')
          """,
        arguments: [accountID, itemID])
    }

    try SchemaV1.migrator().migrate(queue)

    try queue.read { db in
      #expect(try db.columns(in: "download").contains { $0.name == "requestSource" })
      #expect(try db.columns(in: "rssDownload").contains { $0.name == "requestSource" })
      let record = try #require(try DownloadRecord.fetchOne(db))
      #expect(record.requestSource == nil, "rows from before v108 never learn their source")
    }
  }

  // MARK: - Emission

  @Test("byte progress is quantised to a hundredth of the total, or a mebibyte without one")
  func progressIsQuantised() {
    #expect(DownloadActivityProjection.quantizedBytes(received: 1_234, expected: 100_000) == 1_000)
    #expect(DownloadActivityProjection.quantizedBytes(received: 99_999, expected: 100_000) == 99_000)
    #expect(DownloadActivityProjection.quantizedBytes(received: 100_000, expected: 100_000) == 100_000)
    #expect(
      DownloadActivityProjection.quantizedBytes(received: 3_500_000, expected: nil) == 3_145_728)
  }

  @Test("the observation follows a transfer from queued to finished")
  func theObservationFollowsATransfer() async throws {
    let fixture = try await Fixture.make()
    let item = try await fixture.insertItem("observed")
    let download = try await fixture.insertDownload(item: item, ino: "a", state: .pending, received: 0)
    let observations = PersistenceObservationCollector(fixture.reading.observeDownloadActivity())
    #expect(await TestSupport.waitUntil { observations.values.last?.only?.status == .queued })

    _ = try await fixture.store.transitionAsync(downloadId: download, to: .downloading)
    _ = try await fixture.store.updateProgressAsync(downloadId: download, receivedBytes: 500)
    #expect(
      await TestSupport.waitUntil {
        observations.values.last?.only?.receivedBytes == 500
      })

    _ = try fixture.store.complete(downloadId: download, finalSizeBytes: 1000)
    #expect(await TestSupport.waitUntil { observations.values.last?.isEmpty == true })
  }
}

// MARK: - Fixture

extension DownloadActivityReadingTests {
  struct Fixture {
    let database: AppDatabase
    let accountID: Int64
    let libraryID: Int64
    let store: DownloadStore
    let rssStore: RSSDownloadStore
    let reading: DefaultDownloadActivityReading

    static func make() async throws -> Fixture {
      let database = try AppDatabase.inMemory()
      let (accountID, libraryID) = try await database.writeAsync { db in
        let accountID = try PersistenceFixtures.insertAccount(in: db)
        var library = LibraryRecord(
          accountId: accountID, serverLibraryId: "lib-1", mediaType: "book", name: "Library")
        try library.insert(db)
        return (accountID, library.id!)
      }
      return Fixture(
        database: database, accountID: accountID, libraryID: libraryID,
        store: try DownloadStore(database: database),
        rssStore: try RSSDownloadStore(database: database),
        reading: DefaultDownloadActivityReading(database: database))
    }

    func insertItem(
      _ serverItemID: String, title: String = "Title", author: String? = nil,
      mediaKind: String = "book"
    ) async throws -> Int64 {
      try await PersistenceFixtures.insertItem(
        database, accountId: accountID, libraryId: libraryID, serverItemId: serverItemID,
        mediaKind: mediaKind, title: title, author: author)
    }

    @discardableResult
    func insertDownload(
      item: Int64, episode: Int64? = nil, ino: String, state: DownloadState, received: Int64,
      mediaKind: DownloadMediaKind = .audio, origin: DownloadOrigin = .manual,
      holdReason: DownloadHoldReason? = nil
    ) async throws -> Int64 {
      try await database.writeAsync { db in
        var record = DownloadRecord(
          accountId: accountID, itemId: item, podcastEpisodeId: episode, serverFileIno: ino,
          orderIndex: 0, destinationRelativePath: "\(item)/\(ino)", expectedBytes: 1000,
          expectedMimeType: "audio/mp4", fileDurationSeconds: 60, receivedBytes: received,
          state: state, holdReason: holdReason, origin: origin, mediaKind: mediaKind)
        try record.insert(db)
        return record.id!
      }
    }

    func insertRSSEpisode(
      _ identityKey: String, feedTitle: String = "Feed", episodeTitle: String? = nil,
      declaredBytes: Int64? = 1000, artworkURL: URL? = nil,
      requestSource: DownloadRequestSource? = nil
    ) async throws -> (feedID: Int64, downloadID: Int64) {
      let feedID = try await RSSFeedStore(database: database).subscribe(
        feedURL: URL(string: "https://example.com/\(identityKey).xml")!, title: feedTitle,
        author: nil, synopsis: nil, artworkURL: artworkURL, subscribedAt: Date())
      let episodes = RSSEpisodeStore(database: database)
      _ = try await episodes.applyRefresh(
        feedId: feedID,
        episodes: [
          RSSEpisodeUpsert(
            identityKey: identityKey, title: episodeTitle,
            enclosureURL: URL(string: "https://example.com/\(identityKey).mp3")!,
            enclosureType: "audio/mpeg", declaredBytes: declaredBytes)
        ])
      let episode = try #require(await episodes.fetchEpisode(feedId: feedID, identityKey: identityKey))
      let download = try await rssStore.claimOrCreateAsync(
        episodeId: try #require(episode.id), requestSource: requestSource)
      return (feedID, try #require(download.id))
    }
  }
}

extension Array {
  fileprivate var only: Element? { count == 1 ? first : nil }
}
