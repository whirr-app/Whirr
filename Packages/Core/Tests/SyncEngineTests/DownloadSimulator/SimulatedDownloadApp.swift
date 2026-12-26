import Foundation
import GRDB
import Persistence
import TestSupport
import Testing

@testable import ABSApi
@testable import SyncEngine

/// Everything on the phone that outlives the app.
final class SimulatedPhone: Sendable {
  let clock: FakeSyncClock
  let service = FakeTransferService()
  let server = SimulatedDownloadServer()
  let preferences = FakeDownloadPreferences()
  let network = FakeNetworkConditions()
  let space = FakeFreeSpaceReporting()
  let tokens = InMemoryTokenStore()
  let isOnline = Locked(true)
  let config: ABSServerConfig
  let account: TokenAccount
  let databaseURL: URL
  let filesURL: URL

  static let clientUUID = "phone"
  static let userID = "user-1"

  init(clock: FakeSyncClock, databaseURL: URL, filesURL: URL) throws {
    self.clock = clock
    self.databaseURL = databaseURL
    self.filesURL = filesURL
    config = try ABSServerConfig(url: try #require(URL(string: "https://simulator.example.test")))
    account = try TokenAccount(
      credentialNamespace: AccountRecord.credentialNamespace(forClientUUID: Self.clientUUID), userID: Self.userID)
    try tokens.save(SimulatedDownloadServer.tokens(1), for: account)
  }

  func canMove(_ transfer: FakeTransferService.Transfer) -> Bool {
    transfer.isRunning && isOnline.value && server.isUp
      && (network.isMetered == false || transfer.allowsMobileData)
  }

  func connectTransfers() {
    service.connect(canMove: canMove, accepts: server.accepts(token:))
  }

  /// The library, as a sync leaves it. Episodes carry their stored audio file.
  func seed(_ database: AppDatabase) async throws -> Int64 {
    let url = config.baseURL.absoluteString
    let accountID = try await database.writeAsync { db in
      var account = AccountRecord(
        clientUUID: Self.clientUUID, serverBaseURL: url, serverUserId: Self.userID, serverVersion: "2.35.1")
      try account.insert(db)
      return account.id!
    }
    let libraryID = try await database.writeAsync { db in
      var library = LibraryRecord(
        accountId: accountID, serverLibraryId: "library", mediaType: "book", name: "Simulated")
      try library.insert(db)
      return library.id!
    }
    let items = ItemDAO(database: database)
    for book in SimulatedDownload.books {
      _ = try await items.upsertAsync(
        ItemRecord(
          accountId: accountID, libraryId: libraryID, serverItemId: book.itemID, mediaKind: "book",
          title: book.itemID, sortTitle: book.itemID, durationSeconds: 600, numAudioFiles: book.files.count,
          seriesName: "Series #\(book.itemID.suffix(1))"))
    }
    let show = try await items.upsertAsync(
      ItemRecord(
        accountId: accountID, libraryId: libraryID, serverItemId: SimulatedDownload.show, mediaKind: "podcast",
        title: "Show", sortTitle: "show"))
    for episode in SimulatedDownload.episodes {
      _ = try await PodcastEpisodeDAO(database: database).upsertAsync(
        PodcastEpisodeRecord(
          accountId: accountID, itemId: try #require(show.id), serverEpisodeId: try #require(episode.episodeID),
          title: episode.rawValue, publishedAt: clock.now().addingTimeInterval(-86_400),
          storedAudioIno: episode.files[0].ino,
          storedAudioExpectedSize: episode.files[0].size, storedAudioMimeType: "audio/mpeg",
          storedAudioDurationSeconds: 60, lastSeenGeneration: 1))
    }
    try await SimulatedDownloadApp.store([], in: database, accountID: accountID)
    return accountID
  }
}

/// Applies the file protection the app does, which is one more place a process can die.
private struct CrossingFileAttributes: FileAttributeApplying {
  let life: SimulatedLife

  func protectDirectory(at directoryURL: URL) throws {}
  func protectDatabaseArtifacts(at databaseURL: URL) throws {}
  func protectDownloadsRoot(at directoryURL: URL) throws {}
  func protectDownloadedFile(at fileURL: URL) throws { life.cross {} }
}

/// One run of the app: the real download graph, wired as `AppEnvironment` wires it.
final class SimulatedDownloadApp: Sendable {
  /// What became of something the listener did.
  struct Deed: Sendable, Equatable {
    enum Result: Sendable, Equatable {
      case done
      case refused(String)
      case cutOff
    }

    let act: DownloadAct
    var result: Result
  }

  let phone: SimulatedPhone
  let database: AppDatabase
  let life = SimulatedLife()
  let adapter: SimulatedTransferAdapter
  let link: SimulatedDownloadLink
  let client: ABSClient
  let downloads: DownloadStore
  let coordinator: DownloadCoordinator
  /// What the App's buttons reach.
  let byHand: any DownloadIntents
  let queue: ListeningQueueStore
  private let queueing: QueueAutoDownload
  private let queueReconciler: QueueAutoDownloadReconciler
  private let shelf: SavedShelfAutoDownload
  private let podcasts: PodcastAutoDownloadCoordinator
  private let podcastReaper: PodcastAutoDownloadReaper
  private let podcastSettings: PodcastSettingsStore
  let pins: PinnedListStore
  private let pinnedLists: PinnedListDownloadReconciler
  private let smartLists: SmartListDownloadReconciler
  private let series: SeriesSuccessorDownloadReconciler
  private let accountID: Int64
  /// In the order they were begun.
  private let deeds = Locked<[Deed]>([])

  init(
    phone: SimulatedPhone, database: AppDatabase, accountID: Int64, fault: SimulatedTransferAdapter.Fault?
  ) throws {
    self.phone = phone
    self.database = database
    self.accountID = accountID
    let clock = phone.clock
    adapter = SimulatedTransferAdapter(service: phone.service, life: life, fault: fault)
    link = SimulatedDownloadLink(server: phone.server, life: life, isOnline: { phone.isOnline.value })
    client = ABSClient(
      server: phone.config, httpClient: link, tokenStore: phone.tokens, boundAccount: phone.account,
      now: { clock.now() })
    downloads = try DownloadStore(database: database)
    let files = try DownloadFileStore(
      rootURL: phone.filesURL, fileAttributes: CrossingFileAttributes(life: life), downloadStore: downloads)
    coordinator = DownloadCoordinator(
      client: client, database: database, downloadStore: downloads, downloadFileStore: files,
      backgroundTransferring: adapter, downloadPreferences: phone.preferences, networkConditions: phone.network,
      freeSpaceReporting: phone.space, now: { clock.now() })
    let queue = ListeningQueueStore(database: database, accountId: accountID)
    self.queue = queue
    queueing = QueueAutoDownload(
      store: queue, requesting: coordinator.requests(from: .upNext), preferences: phone.preferences,
      networkConditions: phone.network, accountId: accountID, declines: queue, now: { clock.now() })
    queueReconciler = QueueAutoDownloadReconciler(
      candidateProvider: queue, requesting: coordinator.requests(from: .upNext), preferences: phone.preferences,
      networkConditions: phone.network, accountId: accountID, declines: queue, now: { clock.now() })
    pins = PinnedListStore(database: database)
    pinnedLists = PinnedListDownloadReconciler(
      accountID: accountID, store: pins, requesting: coordinator.requests(from: .pinnedList), now: { clock.now() })
    let smartListStore = SmartListDownloadStore(database: database, now: { clock.now() })
    let settings = PodcastSettingsStore(database: database, accountId: accountID, now: { clock.now() })
    podcastSettings = settings
    smartLists = SmartListDownloadReconciler(
      accountID: accountID, store: smartListStore, requesting: coordinator.requests(from: .smartList),
      networkConditions: phone.network, nativeSettings: settings, serverSettings: settings, now: { clock.now() })
    series = SeriesSuccessorDownloadReconciler(
      accountID: accountID, store: SeriesSuccessorDownloadStore(database: database),
      successors: DefaultSeriesSuccessorReading(database: database),
      downloads: DefaultDownloadReading(database: database), requesting: coordinator.requests(from: .nextInSeries),
      preferences: phone.preferences, networkConditions: phone.network, now: { clock.now() })
    byHand = UpNextDecliningDownloadIntents(
      wrapping: SmartListDecliningDownloadIntents(
        wrapping: PinnedListDecliningDownloadIntents(
          wrapping: coordinator, declining: pins, accountID: accountID, now: { clock.now() }),
        declining: smartListStore, accountID: accountID, now: { clock.now() }),
      declining: queue, now: { clock.now() })
    let saved = SavedShelfStore(database: database, accountId: accountID, now: { clock.now() })
    shelf = SavedShelfAutoDownload(
      store: saved, targets: saved, requesting: coordinator.requests(from: .savedForLater),
      preferences: phone.preferences, networkConditions: phone.network, accountId: accountID, now: { clock.now() })
    let lifecycle = FakeAccountLifecycle()
    lifecycle.isAuthenticated = true
    podcasts = PodcastAutoDownloadCoordinator(
      selecting: PodcastAutoDownloadSelectionStore(database: database, accountId: accountID, now: { clock.now() }),
      planner: coordinator, accountLifecycle: lifecycle, networkConditions: phone.network,
      podcastSettingsReading: podcastSettings, lowDiskGating: coordinator, accountId: accountID,
      now: { clock.now() })
    podcastReaper = PodcastAutoDownloadReaper(
      reapCandidateProvider: PodcastAutoDownloadReapStore(database: database, accountId: accountID),
      purging: coordinator, accountId: accountID, now: { clock.now() })
    life.onDeath { try? database.dbWriter.close() }
  }

  // MARK: - What the app does by itself

  /// `DownloadCoordinator.make` runs a pass on each network change.
  func networkChanged() async { await coordinator.schedule() }

  /// What coming to the front starts, and leaving a metered link.
  func runAutomation() async {
    await queueReconciler.run()
    await pinnedLists.run()
    await smartLists.run()
    await series.run()
  }

  /// Home's shelf of recent episodes, which writes each one it shows.
  func refreshHome() async throws {
    let episodes = try await database.readAsync { db in try PodcastEpisodeRecord.fetchAll(db) }
    _ = try await RecentEpisodeStore(database: database).apply(
      accountId: accountID,
      episodes: episodes.map { episode in
        RecentEpisodeUpsert(
          serverItemID: SimulatedDownload.show, serverEpisodeID: episode.serverEpisodeId, title: episode.title,
          subtitle: nil, episodeDescription: nil, seasonNumber: nil, episodeNumber: nil, episodeType: nil,
          mimeType: nil, durationSeconds: nil, sizeBytes: nil, publishedAt: episode.publishedAt,
          storedAudio: episode.storedAudioIno.map {
            RecentEpisodeAudio(
              ino: $0, expectedSize: episode.storedAudioExpectedSize ?? 0, mimeType: "audio/mpeg", durationSeconds: 60)
          })
      })
  }

  /// The playlist as the server now has it.
  func refreshPlaylist(_ members: [SimulatedDownload]) async throws {
    try await Self.store(members, in: database, accountID: accountID)
    await pinnedLists.run()
  }

  static let playlist = LibraryCollectionKey(serverLibraryID: "library", kind: .playlist, serverID: "playlist")

  static func store(_ members: [SimulatedDownload], in database: AppDatabase, accountID: Int64) async throws {
    let list = LibraryCollectionSnapshotList(
      serverID: playlist.serverID, name: "Playlist", description: nil, lastUpdate: nil,
      members: members.map { LibraryCollectionSnapshotMember(serverItemID: $0.itemID, serverEpisodeID: $0.episodeID) })
    try await LibraryCollectionStore(database: database).replaceSnapshot(
      accountID: accountID, libraryID: "library", kind: .playlist, lists: [list])
  }

  func smartList(_ isOn: Bool) async throws {
    let lists = try await database.readAsync { db in try Int64.fetchAll(db, sql: "SELECT id FROM smartList") }
    if isOn, lists.isEmpty {
      _ = try await SmartListStore(database: database).create(
        name: "Unplayed", rules: SmartListRules(autoDownload: true), now: phone.clock.now())
    }
    if isOn == false { for list in lists { try await smartLists.deleteList(list) } }
    await smartLists.run()
  }

  func listen(to target: SimulatedDownload) async throws {
    try await saveProgress(target, at: 200, isFinished: false)
    await series.run()
  }

  /// What refreshing a show ends with.
  func refreshShow() async {
    await podcasts.run()
    await podcastReaper.reap()
  }

  func downloadNewEpisodes(keep: Int?) async throws {
    if let keep { try await podcastSettings.setGlobalKeepLatestCount(keep) }
    try await podcastSettings.setGlobalAutoDownloadEnabled(keep != nil)
  }

  func deletePlayedAutomatic(_ isOn: Bool) async throws { try await podcastSettings.setGlobalDeleteAfterPlayed(isOn) }

  func publish(_ target: SimulatedDownload) async throws {
    let now = phone.clock.now()
    try await database.writeAsync { db in
      try db.execute(
        sql: "UPDATE podcastEpisode SET publishedAt = ? WHERE serverEpisodeId = ?", arguments: [now, target.episodeID])
    }
  }

  func mobileDataSettingChanged() async { await coordinator.simulatePreferenceChange() }

  func signIn() async throws {
    let tokens = phone.server.signIn()
    try phone.tokens.save(tokens, for: phone.account)
    await client.replaceTokensInCachedClient(tokens, for: phone.account)
    await coordinator.handleSuccessfulReauthentication()
  }

  /// Hands the coordinator the next event the adapter holds. False if there was none.
  func handleNextEvent() async -> Bool {
    guard life.isAlive, let event = adapter.nextEvent() else { return false }
    await coordinator.handleTransferEvent(event)
    return true
  }

  // MARK: - What the listener does

  func takeDeeds() -> [Deed] {
    deeds.withValue { deeds in
      defer { deeds = [] }
      return deeds
    }
  }

  func perform(_ act: DownloadAct) async {
    // The App offers Remove only for a download it can show.
    if case .remove(let target) = act, await isShown(target) == false { return }
    let index = deeds.withValue { deeds in
      deeds.append(Deed(act: act, result: .cutOff))
      return deeds.count - 1
    }
    var result = Deed.Result.done
    do { try await attempt(act) } catch { result = .refused("\(error)") }
    guard life.isAlive else { return }
    deeds.withValue { $0[index].result = result }
  }

  private func isShown(_ target: SimulatedDownload) async -> Bool {
    let rows = (try? await downloads.fetchAllAsync()) ?? []
    return rows.contains { row in target.files.contains { $0.ino == row.serverFileIno } }
  }

  private func attempt(_ act: DownloadAct) async throws {
    switch act {
    case .download(let target):
      if let episode = target.episodeID {
        try await byHand.requestEpisodeDownload(itemID: target.itemID, episodeID: episode)
      } else {
        try await byHand.requestDownload(itemID: target.itemID)
      }
    case .remove(let target):
      if let episode = target.episodeID {
        try await byHand.purgeEpisodeDownload(itemID: target.itemID, episodeID: episode, source: .contextMenu)
      } else {
        try await byHand.purgeItemDownload(itemID: target.itemID, source: .itemDetail)
      }
    case .pause(let target):
      if let episode = target.episodeID {
        try await byHand.pauseEpisodeDownload(itemID: target.itemID, episodeID: episode)
      } else {
        try await byHand.pauseItemDownload(itemID: target.itemID)
      }
    case .resume(let target):
      if let episode = target.episodeID {
        try await byHand.resumeEpisodeDownload(itemID: target.itemID, episodeID: episode)
      } else {
        try await byHand.resumeItemDownload(itemID: target.itemID)
      }
    case .removeAll: try await byHand.purgeAllDownloads(source: .storage)
    case .queue(let target): _ = try await queueing.append(identity: target.identity, chapter: nil)
    case .unqueue(let target): try await queueing.remove(identity: target.identity)
    case .save(let target):
      let identity = SavedShelfIdentity.resolving(itemID: target.itemID, episodeID: target.episodeID)!
      try await shelf.remove(identity)
      _ = try await shelf.save(identity)
    case .finish(let target): try await finish(target)
    case .pin: try await pinnedLists.pin(Self.playlist)
    case .unpin: try await pinnedLists.unpin(Self.playlist)
    }
  }

  /// Playback's own order: out of Up Next, marked finished, deleted, then the reaper.
  private func finish(_ target: SimulatedDownload) async throws {
    try await queueing.remove(identity: target.identity)
    try await saveProgress(target, at: 600, isFinished: true)
    if phone.preferences.deleteWhenFinished {
      if let episode = target.episodeID {
        try? await coordinator.purgeEpisodeDownload(
          itemID: target.itemID, episodeID: episode, source: .finishedDownloadAutoDelete)
      } else {
        try? await coordinator.purgeItemDownload(itemID: target.itemID, source: .finishedDownloadAutoDelete)
      }
    }
    await podcastReaper.reap()
  }

  private func saveProgress(_ target: SimulatedDownload, at time: Double, isFinished: Bool) async throws {
    let accountID = accountID
    let now = phone.clock.now()
    try await database.writeAsync { db in
      let itemID = try Int64.fetchOne(
        db, sql: "SELECT id FROM item WHERE serverItemId = ?", arguments: [target.itemID])!
      let episodeID = try target.episodeID.flatMap {
        try Int64.fetchOne(db, sql: "SELECT id FROM podcastEpisode WHERE serverEpisodeId = ?", arguments: [$0])
      }
      try db.execute(
        sql: "DELETE FROM mediaProgress WHERE itemId = ? AND podcastEpisodeId IS ?", arguments: [itemID, episodeID])
      var progress = MediaProgressRecord(
        accountId: accountID, itemId: itemID, podcastEpisodeId: episodeID, currentTime: time,
        isFinished: isFinished, localSequence: 1, origin: .local, originKey: SimulatedPhone.clientUUID,
        lastActivityAt: now, lastListenedAt: now)
      try progress.insert(db)
    }
  }
}

extension DownloadCoordinator {
  /// What `make`'s subscription does when the mobile-data setting changes.
  fileprivate func simulatePreferenceChange() async {
    appliedCellularPreference = nil
    await schedule()
  }
}
