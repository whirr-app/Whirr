import Foundation
import GRDB
import TestSupport
import Testing

@testable import Persistence

extension StorageEvictionStoreTests {
  struct Fixture {
    let database: AppDatabase
    let accountID: Int64
    let libraryID: Int64
    let downloadStore: DownloadStore
    let rssStore: RSSDownloadStore
    let store: StorageEvictionStore

    init(database: AppDatabase) async throws {
      self.database = database
      (accountID, libraryID) = try await Self.insertAccountAndLibrary(database)
      downloadStore = try DownloadStore(database: database)
      rssStore = try RSSDownloadStore(database: database)
      store = StorageEvictionStore(database: database, accountId: accountID)
    }

    func insertItem(serverItemID: String, mediaKind: String = "book") async throws -> Int64 {
      try await database.writeAsync { db in
        var item = PersistenceFixtures.item(
          accountId: accountID, libraryId: libraryID, serverItemId: serverItemID,
          mediaKind: mediaKind, title: serverItemID, sortTitle: serverItemID)
        try item.insert(db)
        return item.id!
      }
    }

    func insertEpisode(
      itemID: Int64, serverEpisodeID: String, publishedAt: Date? = nil, softDeleted: Bool = false
    ) async throws -> Int64 {
      try await database.writeAsync { db in
        var episode = PersistenceFixtures.episode(
          accountId: accountID, itemId: itemID, serverEpisodeId: serverEpisodeID,
          title: serverEpisodeID, publishedAt: publishedAt, lastSeenGeneration: 1,
          softDeleted: softDeleted)
        try episode.insert(db)
        return episode.id!
      }
    }

    @discardableResult
    func insertProgress(
      itemID: Int64, episodeID: Int64? = nil, isFinished: Bool, lastActivityAt: Date?
    ) async throws -> Int64 {
      try await database.writeAsync { db in
        var progress = MediaProgressRecord(
          accountId: accountID, itemId: itemID, podcastEpisodeId: episodeID,
          currentTime: isFinished ? 100 : 10, isFinished: isFinished, localSequence: 1,
          origin: .local, originKey: "client", lastActivityAt: lastActivityAt)
        try progress.insert(db)
        return progress.id!
      }
    }

    @discardableResult
    func insertCompletedDownload(
      itemID: Int64, episodeID: Int64? = nil, bytes: Int64, mediaKind: DownloadMediaKind = .audio
    ) throws -> Int64 {
      let record = try downloadStore.enqueue(
        accountId: accountID, itemId: itemID, podcastEpisodeId: episodeID,
        serverFileIno: UUID().uuidString, orderIndex: 0,
        destinationRelativePath: "\(UUID().uuidString).bin", expectedBytes: bytes,
        expectedMimeType: mediaKind == .ebook ? "application/epub+zip" : "audio/mp4",
        fileDurationSeconds: mediaKind == .ebook ? 0 : 60, mediaKind: mediaKind)
      _ = try downloadStore.transition(downloadId: record.id!, to: .downloading)
      return try downloadStore.complete(downloadId: record.id!, finalSizeBytes: bytes).id!
    }

    func insertRSSFeed(title: String) async throws -> Int64 {
      try await RSSFeedStore(database: database).subscribe(
        feedURL: URL(string: "https://example.com/\(UUID().uuidString).xml")!, title: title,
        author: nil, synopsis: nil, artworkURL: nil, subscribedAt: Date())
    }

    func insertRSSDownload(
      key: String, bytes: Int64, publishedAt: Date? = nil, origin: DownloadOrigin = .manual,
      feedID: Int64? = nil
    ) async throws -> (feedID: Int64, episodeID: Int64, downloadID: Int64) {
      let resolvedFeedID: Int64
      if let feedID {
        resolvedFeedID = feedID
      } else {
        resolvedFeedID = try await insertRSSFeed(title: key)
        try await RSSFeedSettingsStore(database: database).setKeepLatestOverride(
          feedId: resolvedFeedID, count: 0)
      }
      let episodeStore = RSSEpisodeStore(database: database)
      _ = try await episodeStore.applyRefresh(
        feedId: resolvedFeedID,
        episodes: [
          RSSEpisodeUpsert(
            identityKey: key, title: key,
            enclosureURL: URL(string: "https://example.com/\(UUID().uuidString).mp3")!,
            enclosureType: "audio/mpeg", declaredBytes: bytes, publishedAt: publishedAt)
        ])
      let episode = try #require(
        await episodeStore.fetchEpisode(feedId: resolvedFeedID, identityKey: key))
      let row = try await rssStore.claimOrCreateAsync(
        episodeId: try #require(episode.id), origin: origin)
      let downloadID = try #require(row.id)
      _ = try await rssStore.transitionAsync(downloadId: downloadID, to: .downloading)
      _ = try await rssStore.completeAsync(downloadId: downloadID, actualBytes: bytes)
      return (resolvedFeedID, try #require(episode.id), downloadID)
    }

    @discardableResult
    func insertInFlightDownload(
      itemID: Int64, episodeID: Int64? = nil, holdReason: DownloadHoldReason? = nil,
      mediaKind: DownloadMediaKind = .audio
    ) throws -> Int64 {
      let record = try downloadStore.enqueue(
        accountId: accountID, itemId: itemID, podcastEpisodeId: episodeID,
        serverFileIno: UUID().uuidString, orderIndex: 1,
        destinationRelativePath: "in-flight.bin", expectedBytes: 200,
        expectedMimeType: mediaKind == .supplement ? "application/pdf" : "audio/mp4",
        fileDurationSeconds: mediaKind == .supplement ? 0 : 60, mediaKind: mediaKind)
      _ = try downloadStore.transition(downloadId: record.id!, to: .downloading)
      if let holdReason {
        return try downloadStore.transition(
          downloadId: record.id!, to: .pending, holdReason: holdReason
        ).id!
      }
      return record.id!
    }

    func insertPlaybackSession(itemID: Int64, episodeID: Int64? = nil) async throws {
      try await database.writeAsync { db in
        var session = PlaybackSessionRecord(
          accountId: accountID, clientSessionId: UUID().uuidString, itemId: itemID,
          podcastEpisodeId: episodeID, startedAt: Date(), updatedAt: Date(), state: .active)
        try session.insert(db)
      }
    }

    func insertQueueEntry(itemID: Int64, episodeID: Int64? = nil) async throws {
      try await database.writeAsync { db in
        var entry = ListeningQueueEntryRecord(
          accountId: accountID, itemId: itemID, podcastEpisodeId: episodeID, position: 0)
        try entry.insert(db)
      }
    }

    func insertRSSQueueEntry(episodeID: Int64) async throws {
      try await database.writeAsync { db in
        var entry = RSSListeningQueueEntryRecord(
          rssEpisodeId: episodeID, position: 0)
        try entry.insert(db)
      }
    }

    func insertGlobalPodcastSettings(keepLatestCount: Int) async throws {
      try await database.writeAsync { db in
        let settings = PodcastSettingsRecord(
          accountId: accountID, autoDownloadEnabled: true, keepLatestCount: keepLatestCount,
          enabledAt: Date(timeIntervalSince1970: 1))
        try settings.save(db)
      }
    }

    private static func insertAccountAndLibrary(_ database: AppDatabase) async throws -> (
      accountID: Int64, libraryID: Int64
    ) {
      try await database.writeAsync { db in
        var account = AccountRecord(
          clientUUID: UUID().uuidString, serverBaseURL: "https://example.com",
          serverUserId: UUID().uuidString, serverVersion: "2.10.0")
        try account.insert(db)
        var library = LibraryRecord(
          accountId: account.id!, serverLibraryId: UUID().uuidString, mediaType: "book",
          name: "Library")
        try library.insert(db)
        return (account.id!, library.id!)
      }
    }
  }
}
