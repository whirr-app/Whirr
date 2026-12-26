#if targetEnvironment(simulator)
  import ABSApi
  import Foundation
  import GRDB
  import Persistence
  import SyncEngine
  import TestSupport
  import Testing

  @testable import Whirr

  /// Synthetic rows only. The fixture service accepts the same bytes on both routes.
  struct DownloadLoopbackFixture {
    let base: URL
    let rss: Bool
    let bytes: Int64
    let count: Int

    var name: String { rss ? "rss" : "abs" }

    func request(_ index: Int) -> URLRequest {
      let path = rss ? "episode/\(bytes)-\(index).mp3" : "api/items/book/file/\(bytes)-\(index)/download"
      var request = URLRequest(url: base.appendingPathComponent(path))
      if !rss { request.setValue("Bearer fixture", forHTTPHeaderField: "Authorization") }
      return request
    }

    func runWhirr(in scope: OnDiskDatabaseScope) async throws -> [String: [UInt64]] {
      let db = try scope.open()
      let root = scope.directoryURL.appendingPathComponent("audio")
      let abs = try DownloadStore(database: db)
      let feeds = try RSSDownloadStore(database: db)
      let absFiles = try DownloadFileStore(rootURL: root, fileAttributes: InertFileAttributes(), downloadStore: abs)
      let rssFiles = try RSSFileStore(rootURL: root, fileAttributes: InertFileAttributes(), downloadStore: feeds)
      let client = rss ? nil : try await seedBook(db, abs)
      if rss { try await seedEpisodes(db, feeds) }
      let timeline = LoopbackTimeline()
      let adapter = BackgroundDownloadSessionAdapter(
        sessionIdentifier: "whirr.loopback.\(UUID().uuidString)", fileMover: timeline,
        sessionFactory: { identifier, delegate, queue in
          #if DEBUG
            let config = RealBackgroundDownloadSessionFactory.makeConfiguration(identifier: identifier)
            config.httpMaximumConnectionsPerHost = DownloadCoordinator.maxConcurrentTransfers
            let real = RealBackgroundDownloadSession(
              session: URLSession(configuration: config, delegate: delegate, delegateQueue: queue))
          #else
            let real = RealBackgroundDownloadSessionFactory.make(identifier, delegate, queue)
          #endif
          return TimedSession(real: real, timeline: timeline)
        })
      defer { adapter.invalidate() }
      let coordinator = DownloadCoordinator.make(
        client: client, database: db, downloadStore: abs, downloadFileStore: absFiles,
        backgroundTransferring: adapter, downloadPreferences: FakeDownloadPreferences(),
        networkConditions: FakeNetworkConditions(), rssDownloadStore: feeds, rssFileStore: rssFiles)
      let start = DispatchTime.now().uptimeNanoseconds
      await coordinator.reconcileAfterLaunch()
      try await waitForCompletion(abs, feeds)
      let elapsed = DispatchTime.now().uptimeNanoseconds - start
      await coordinator.teardown()
      let urls =
        rss
        ? try feeds.fetchAll().map { rssFiles.absoluteURL(forRelativePath: $0.relativePath) }
        : try abs.fetchAll().map { absFiles.absoluteURL(forRelativePath: $0.destinationRelativePath) }
      try #require(urls.count == count)
      for url in urls {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        try #require(size == Int(bytes))
      }
      let created = timeline.created.value
      let moved = timeline.moved.value
      try #require(created.count == count && moved.count == count)
      return [
        "created_ns": created.map { $0 - start }, "moved_ns": moved.map { $0 - start },
        "move_cost_ns": timeline.cost.value, "complete_ns": [elapsed],
      ]
    }

    private func waitForCompletion(_ abs: DownloadStore, _ feeds: RSSDownloadStore) async throws {
      // Bound the probe load on the same database the coordinator is writing.
      var nextRead = ContinuousClock.now
      var states: [DownloadState] = []
      let outcome = await awaitCondition("all fixture downloads reached a terminal state", timeout: 60) {
        guard ContinuousClock.now >= nextRead else { return false }
        do {
          states = rss ? try await feeds.fetchAllAsync().map(\.state) : try await abs.fetchAllAsync().map(\.state)
        } catch {
          Issue.record(error)
          return true
        }
        nextRead = ContinuousClock.now + .milliseconds(5)
        return states.contains(.failed) || (states.count == count && states.allSatisfy { $0 == .completed })
      }
      guard case .observed = outcome else { throw URLError(.timedOut) }
      try #require(states.count == count && states.allSatisfy { $0 == .completed })
    }

    private func seedEpisodes(_ db: AppDatabase, _ store: RSSDownloadStore) async throws {
      let id = try await RSSFeedStore(database: db).subscribe(
        feedURL: base.appendingPathComponent("feed"), title: "Fixture", author: nil,
        synopsis: nil, artworkURL: nil, subscribedAt: Date())
      let episodes = RSSEpisodeStore(database: db)
      _ = try await episodes.applyRefresh(
        feedId: id,
        episodes: (0..<count).map { index in
          RSSEpisodeUpsert(
            identityKey: String(index), title: "Episode", enclosureURL: request(index).url!,
            enclosureType: "audio/mpeg", declaredBytes: bytes)
        })
      for index in 0..<count {
        let episode = try await episodes.fetchEpisode(feedId: id, identityKey: String(index))
        let rowID = try #require(episode?.id)
        _ = try await store.claimOrCreateAsync(episodeId: rowID)
      }
    }

    private func seedBook(_ db: AppDatabase, _ store: DownloadStore) async throws -> ABSClient {
      let uuid = UUID().uuidString
      let account = try TokenAccount(
        credentialNamespace: AccountRecord.credentialNamespace(forClientUUID: uuid), userID: "test")
      let tokens = InMemoryTokenStore()
      try tokens.save(TokenPair(accessToken: "fixture", refreshToken: nil), for: account)
      let (accountID, libraryID) = try await db.writeAsync { db in
        var record = AccountRecord(
          clientUUID: uuid, serverBaseURL: base.absoluteString, serverUserId: "test", serverVersion: "2.35.1")
        try record.insert(db)
        var library = LibraryRecord(
          accountId: record.id!, serverLibraryId: "library", mediaType: "book", name: "Library")
        try library.insert(db)
        return (record.id!, library.id!)
      }
      let item = try await ItemDAO(database: db).upsertAsync(
        ItemRecord(
          accountId: accountID, libraryId: libraryID,
          serverItemId: "book", mediaKind: "book", title: "Book", sortTitle: "book"))
      let itemID = try #require(item.id)
      for index in 0..<count {
        let ino = "\(bytes)-\(index)"
        let path = DownloadFileStore.destinationRelativePath(
          accountId: accountID, itemId: itemID,
          podcastEpisodeId: nil, orderIndex: index, serverFileIno: ino, mimeType: "audio/mpeg")
        _ = try await store.enqueueAsync(
          accountId: accountID, itemId: itemID, serverFileIno: ino,
          orderIndex: index, destinationRelativePath: path, expectedBytes: bytes, expectedMimeType: "audio/mpeg",
          fileDurationSeconds: 60)
      }
      return ABSClient.production(server: try ABSServerConfig(url: base), account: account, tokenStore: tokens)
    }
  }

  private nonisolated final class LoopbackTimeline: BackgroundDownloadFileMoving {
    let created = Locked<[UInt64]>([])
    let moved = Locked<[UInt64]>([])
    let cost = Locked<[UInt64]>([])

    func moveDownloadedFile(from temporaryURL: URL, to destinationURL: URL) throws {
      let start = DispatchTime.now().uptimeNanoseconds
      try FileManagerDownloadFileMover().moveDownloadedFile(from: temporaryURL, to: destinationURL)
      let end = DispatchTime.now().uptimeNanoseconds
      moved.withValue { $0.append(end) }
      cost.withValue { $0.append(end - start) }
    }
  }

  private nonisolated final class TimedSession: BackgroundDownloadSessionProviding {
    let real: BackgroundDownloadSessionProviding
    let timeline: LoopbackTimeline

    init(real: BackgroundDownloadSessionProviding, timeline: LoopbackTimeline) {
      self.real = real
      self.timeline = timeline
    }

    func makeDownloadTask(for request: URLRequest) -> BackgroundDownloadTaskHandle {
      timeline.created.withValue { $0.append(DispatchTime.now().uptimeNanoseconds) }
      return real.makeDownloadTask(for: request)
    }

    func pendingTasks(completion: @escaping @Sendable ([BackgroundDownloadTaskHandle]) -> Void) {
      real.pendingTasks(completion: completion)
    }

    func invalidateAndCancel() { real.invalidateAndCancel() }
  }
#endif
