import Foundation
import GRDB
import Persistence
import PlayerCore
import TestSupport

@testable import ABSApi
@testable import AppModel
@testable import SyncEngine

/// One phone's disk and account, which outlive a launch.
final class SimulatedListeningPhone {
  let fixture: SuiteOnDiskDatabases
  let server = SimulatedPlaybackServer()
  let clock = SimulatedPlaybackClock()
  let sessionCount = Locked(0)
  let tokenStore = InMemoryTokenStore()
  let config: ABSServerConfig
  let account: TokenAccount
  let accountId: Int64

  init() async throws {
    fixture = try await SuiteOnDiskDatabases.acquire(named: "DownloadPromotionSimulatorTests")
    config = try ABSServerConfig(url: URL(string: "https://promotion.example.test")!)
    let clientUUID = "promotion-client"
    account = try TokenAccount(
      credentialNamespace: AccountRecord.credentialNamespace(forClientUUID: clientUUID), userID: "user")
    try tokenStore.save(TokenPair(accessToken: "access", refreshToken: "refresh"), for: account)
    let database = try fixture.scope.open()
    let saved = try AccountDAO(database: database).save(
      AccountRecord(
        clientUUID: clientUUID, serverBaseURL: config.baseURL.absoluteString, serverUserId: "user",
        serverVersion: "2.35.1"))
    let accountId = saved.id!
    let libraryId = try await database.writeAsync { db -> Int64 in
      var library = LibraryRecord(
        accountId: accountId, serverLibraryId: "library", mediaType: "book", name: "Library")
      try library.insert(db)
      return library.id!
    }
    for book in SimulatedBook.allCases {
      try ItemDAO(database: database).upsert(
        ItemRecord(
          accountId: accountId, libraryId: libraryId, serverItemId: book.itemID, mediaKind: "book",
          title: book.itemID, sortTitle: book.itemID))
    }
    self.accountId = accountId
    fixture.scope.close(database)
  }
}

/// One launch of the app: the real player controller, playback model, session coordinator, outbox
/// and downloads over a simulated engine, server and transfer service.
@MainActor
final class SimulatedListeningApp {
  let phone: SimulatedListeningPhone
  let database: AppDatabase
  let work = OutstandingWork()
  let engine = SimulatedAudioEngine()
  let stallDeadline = SimulatedStallDeadline()
  let transfers = FakeBackgroundTransferring()
  let downloadStore: DownloadStore
  let files: DownloadFileStore
  let downloads: PlaybackClosingDownloadIntents
  let reading: RepeatingDownloadReading
  let sync: GatedPlaybackSyncing
  private let sessions: PlaybackSessionCoordinator
  let drainer: OutboxDrainer
  let player: PlayerController
  let model: PlaybackModel

  init(_ phone: SimulatedListeningPhone, plantedFault: PromotionPlantedFault? = nil) throws {
    self.phone = phone
    database = try phone.fixture.scope.open()
    let server = phone.server
    let client = ABSClient(
      server: phone.config, httpClient: FakeHTTPClient(handler: { try server.answer($0) }),
      tokenStore: phone.tokenStore)
    let store = try DownloadStore(database: database)
    downloadStore = store
    files = try DownloadFileStore(
      rootURL: phone.fixture.scope.directoryURL.appendingPathComponent("Downloads", isDirectory: true),
      fileAttributes: InertFileAttributes(), downloadStore: store)
    let coordinator = DownloadCoordinator.make(
      client: client, database: database, downloadStore: store, downloadFileStore: files,
      backgroundTransferring: transfers, downloadPreferences: FakeDownloadPreferences(),
      networkConditions: FakeNetworkConditions(), freeSpaceReporting: FakeFreeSpaceReporting())
    let outbox = try OutboxStore(database: database)
    let clock = phone.clock
    let drainer = OutboxDrainer(
      outboxStore: outbox, database: database, absClient: client, account: phone.account,
      accountId: phone.accountId, clock: { clock.now() })
    self.drainer = drainer
    let sessionCount = phone.sessionCount
    let work = work
    let playback = PlaybackSessionCoordinator(
      client: client, database: database, outbox: outbox, clock: phone.clock,
      clientSessionIDGenerator: {
        let number = sessionCount.withValue { count -> Int in
          count += 1
          return count
        }
        return "00000000-0000-4000-8000-" + String(repeating: "0", count: 12 - "\(number)".count) + "\(number)"
      },
      scheduler: FakePlaybackCadenceScheduling(),
      requestDrain: { await work.track { await drainer.drainOutbox(now: clock.now()) } },
      downloadStore: store, downloadFileStore: files,
      requestLocalSessionUploadDrain: { await work.track { await drainer.drainLocalSessionUploads(now: clock.now()) } })
    sessions = playback
    sync = GatedPlaybackSyncing(base: playback, engine: engine, work: work, plantedFault: plantedFault)
    player = PlayerController(
      engine: engine, clock: phone.clock, preferences: SimulatedPlaybackPreferences(),
      stallScheduler: stallDeadline)
    reading = RepeatingDownloadReading(DefaultDownloadReading(database: database))
    let model = PlaybackModel(
      sync: sync, player: player, account: FakeAccountLifecycle(), appLifecycle: FakeAppLifecycle(),
      bufferingClock: SimulatedBufferingClock(), downloadReading: reading)
    let launch = ContinuousClock.now
    model.promotion.now = { launch.advanced(by: .seconds(clock.now() as Double)) }
    self.model = model
    downloads = PlaybackClosingDownloadIntents(
      wrapping: coordinator, removedEpisodes: { [] },
      closePlayback: { [weak model] removal in
        if plantedFault == .removalOverlooksAWaitingStart {
          await model?.stopOnlyWhatIsLoadedNow(for: removal)
        } else {
          await model?.stopForDownloadRemoval(removal)
        }
      })
  }

  /// Notes beside the server's requests how each report was saved, for a failure's report.
  func noteSavedReports() async {
    let server = phone.server
    await sessions.setTickRecordSink { server.note("report at \($0.position): \($0.outcome) \($0.failedRoutes)") }
  }

  /// What is left of the listening on the phone, for a failure's report.
  func unsentListening() throws -> [String] {
    try database.read { db in
      let sessions = try PlaybackSessionRecord.fetchAll(db).map {
        "session \($0.id ?? 0) \($0.isOffline ? "local" : "streamed") \($0.state) unsent \($0.listenedDeltaSeconds) "
          + "sent \($0.acknowledgedListenedSeconds) at \($0.globalPosition)"
      }
      let queued = try OutboxOperationRecord.fetchAll(db).map {
        "queued \($0.operationKind) \($0.state) session \($0.playbackSessionId ?? 0) "
          + "seconds \($0.payloadAccumulatedDeltaSeconds ?? 0) attempts \($0.attempts) \($0.deadLetterReason ?? "")"
      }
      return sessions + queued
    }
  }

  /// Whether every file of the book is downloaded.
  func isDownloaded(_ book: SimulatedBook) throws -> Bool {
    let rows = try rows(of: book)
    return rows.isEmpty == false && rows.allSatisfy { $0.state == .completed }
  }

  func rows(of book: SimulatedBook) throws -> [DownloadRecord] {
    guard
      let item = try ItemDAO(database: database).fetchOne(accountId: phone.accountId, serverItemId: book.itemID)?.id
    else { return [] }
    return try downloadStore.fetchDownloads(itemId: item)
  }

  func close() { phone.fixture.scope.close(database) }
}

extension PlaybackModel {
  fileprivate func stopOnlyWhatIsLoadedNow(for removal: DownloadRemoval) async {
    if let loadedItemID, removal.includes(itemID: loadedItemID, episodeID: loadedEpisodeID) {
      return await stopForDownloadRemoval(removal)
    }
    await startOperationTail?.value
  }
}
