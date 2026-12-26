import Foundation
import GRDB
import Persistence
import TestSupport
import Testing

@testable import ABSApi
@testable import SyncEngine

/// A device's clock: the shared simulated time, plus how wrong this device is.
struct SimulatedClock: SyncClock {
  let world: FakeSyncClock
  var offset: TimeInterval = 0

  func now() -> Date { world.now().addingTimeInterval(offset) }
}

/// Breaks the construction cycle the app breaks the same way: the drain reports a lost session to
/// the coordinator that requests the drain.
private final class CoordinatorBox: @unchecked Sendable {
  private struct Weak { weak var coordinator: PlaybackSessionCoordinator? }
  private let storage = Locked(Weak())

  var coordinator: PlaybackSessionCoordinator? {
    get { storage.value.coordinator }
    set { storage.withValue { $0.coordinator = newValue } }
  }
}

/// One process lifetime: the objects the app composes over a device's database, wired as in
/// `AppEnvironment+PlaybackComposition.swift` and `AppEnvironment+AudiobookshelfRuntime.swift`.
struct SimulatedProcess {
  let link: SimulatedLink
  let database: AppDatabase
  let scheduler: FakePlaybackCadenceScheduling
  let coordinator: PlaybackSessionCoordinator
  let drains: OutboxDrainRequester
  let items: ItemProgressCoordinator
  /// Drains `items` asked for that have ended. It does not wait for the ones the reader starts.
  let itemDrains: CallRecorder<Bool>
  let resolutions: ResolutionCenter
  let engine: SyncEngine
  let shows: PodcastRefreshCoordinator
  let clock: SimulatedClock
}

/// What a process left behind when it was killed during a request.
struct SimulatedDeath: Sendable {
  var listening: SimulatedListeningLog
  /// The place it had saved in each book.
  var positions: [Double]
  /// The request it died in, and whether the server acted on it.
  var request: String
}

/// What a listener would see of one book on a device, and what it still has to send for it.
struct SimulatedDeviceState: Sendable, Equatable {
  struct Queued: Sendable, Equatable {
    var kind: String
    var state: OutboxOperationState
    var reachedAt: Date?
    /// Set on the device's own "mark finished", unless it says nothing about an episode's place.
    var isExplicitFinish = false
    /// Nil when it belongs to the whole book, as the reader's finish does.
    var medium: SimulatedMedium?
  }

  var position: Double = 0
  /// In seconds, as `SimulatedMove.places` has it.
  var readingPosition: Double = 0
  var isFinished = false
  var serverProgressID: String?
  var queued: [Queued] = []
  var openConflicts = 0
  /// Listening in a session that no queued write or server total covers yet.
  var unsentListening: Double = 0
  /// The Watch reads the server's rows before each start, so a missing row means a reset even when it
  /// never saw that row.
  var asksBeforeStarting = false

  var isHeld: Bool { openConflicts > 0 || queued.contains { $0.state == .needsResolution } }
  var hasUnsent: Bool { queued.isEmpty == false || unsentListening > 0.001 }

  func hasUnsent(in medium: SimulatedMedium) -> Bool {
    queued.contains { $0.medium == nil || $0.medium == medium } || (medium == .listening && unsentListening > 0.001)
  }

  func position(in medium: SimulatedMedium) -> Double { medium == .reading ? readingPosition : position }
}

/// A device's books in order. One queue sends for all of them.
extension [SimulatedDeviceState] {
  var hasUnsent: Bool { contains(where: \.hasUnsent) }
  var queued: [SimulatedDeviceState.Queued] { flatMap(\.queued) }
}

/// A real client over an on-disk database, driven through the calls the app makes.
///
/// Not `Sendable`: one run owns it, and its events are applied one at a time.
final class SimulatedDevice {
  private static let userID = "user-1"

  let index: Int
  /// The scenario's, in order.
  let titles: [SimulatedBook]
  /// The number of each downloaded book.
  private(set) var downloaded: Set<Int>
  private let world: FakeSyncClock
  private let server: FakeAudiobookshelfServer
  private let record: @Sendable (SimulatedRequest) -> Void
  private let scope: OnDiskDatabaseScope
  private let clientUUID: String
  private let config: ABSServerConfig
  let account: TokenAccount
  private let tokens = InMemoryTokenStore()
  private let sessionIDs = Locked(0)
  private(set) var process: SimulatedProcess!
  let connection = SimulatedConnection()
  var player = SimulatedPlayerState()
  /// The book in the player, or the last one that was. The app's bookmark keeps it over a relaunch.
  var book: SimulatedBook
  /// How many times one book took over from another that was playing.
  var switches = 0
  /// How many times the player was closed. It picks which side of that race wins.
  var stops = 0
  /// Where this device's listener went since the runner last collected them.
  var moves: [SimulatedMove] = []
  /// Sessions this device opened since the runner last collected them.
  var starts: [SimulatedStart] = []
  /// Every second a tick has reported, saved or not.
  var reportedListening: Double = 0
  /// Set when the current process died during a request, until the next launch.
  private let death = Locked<Result<SimulatedDeath, any Error>?>(nil)

  init(
    index: Int, titles: [SimulatedBook], isDownloaded: Bool, world: FakeSyncClock,
    server: FakeAudiobookshelfServer, scope: OnDiskDatabaseScope,
    record: @escaping @Sendable (SimulatedRequest) -> Void
  ) async throws {
    self.index = index
    self.titles = titles
    book = titles[0]
    downloaded = isDownloaded ? Set(titles.map(\.number)) : []
    self.world = world
    self.server = server
    self.scope = scope
    self.record = record
    clientUUID = "device-\(index)"
    config = try ABSServerConfig(url: try #require(URL(string: "https://simulator.example.test")))
    account = try TokenAccount(
      credentialNamespace: AccountRecord.credentialNamespace(forClientUUID: clientUUID), userID: Self.userID)
    try tokens.save(TokenPair(accessToken: "simulated-access", refreshToken: "simulated-refresh"), for: account)
    try await seed()
    try await launch()
  }

  // MARK: - Process lifetime

  private var databaseURL: URL { scope.url("device-\(index).sqlite") }
  private var downloadsURL: URL { scope.url("downloads-\(index)") }

  /// Opens the database, composes the client and waits for everything a launch starts.
  func launch() async throws {
    player = SimulatedPlayerState()
    let database = try scope.open(at: databaseURL)
    try await SimulatedListeningLog.install(in: database)
    let clock = SimulatedClock(world: world)
    let (death, titles) = (death, titles)
    death.value = nil
    let link = SimulatedLink(
      device: index, connection: connection, server: server, world: world, record: record,
      die: { request in
        do {
          let left = SimulatedDeath(
            listening: try await SimulatedListeningLog.read(from: database),
            positions: try await Self.state(of: titles, in: database).map(\.position), request: request)
          try database.dbWriter.close()
          death.value = .success(left)
        } catch { death.value = .failure(error) }
      })
    let client = ABSClient(
      server: config, httpClient: link, tokenStore: tokens, boundAccount: account,
      serverDateObserving: AccountServerTimeObserver(database: database), now: { clock.now() })
    let outbox = try OutboxStore(database: database)
    let downloads = try DownloadStore(database: database)
    let files = try DownloadFileStore(
      rootURL: downloadsURL, fileAttributes: InertFileAttributes(), downloadStore: downloads)
    let network = FakeNetworkConditions()
    let scheduler = FakePlaybackCadenceScheduling()
    let box = CoordinatorBox()
    let drains = OutboxDrainRequester(
      accountDAO: AccountDAO(database: database), outboxStore: outbox, database: database, absClient: client,
      notifySessionGoneRecovery: { itemID, episodeID in
        await box.coordinator?.recoverFromSessionGone(itemID: itemID, episodeID: episodeID)
      }, clock: { clock.now() })
    let drain: @Sendable () async -> Void = { await drains.drainOutbox(now: clock.now(), randomUnit: { 0.5 }) }
    let upload: @Sendable () async -> Void = {
      await drains.drainLocalSessionUploads(now: clock.now(), randomUnit: { 0.5 })
    }
    let (prefix, sessionIDs) = (clientUUID, sessionIDs)
    let coordinator = PlaybackSessionCoordinator.make(
      client: client, database: database, outbox: outbox, networkConditions: network, clock: clock,
      clientSessionIDGenerator: {
        let number = sessionIDs.withValue { count in
          count += 1
          return count
        }
        return "\(prefix)-session-\(number)"
      }, scheduler: scheduler,
      requestDrain: drain, downloadStore: downloads, downloadFileStore: files,
      requestLocalSessionUploadDrain: upload)
    box.coordinator = coordinator
    let downloadCoordinator = DownloadCoordinator(
      client: client, database: database, downloadStore: downloads, downloadFileStore: files,
      backgroundTransferring: FakeBackgroundTransferring(), downloadPreferences: FakeDownloadPreferences(),
      networkConditions: network, now: { clock.now() })
    let resolutions = ResolutionCenter(
      database: database, outboxStore: outbox, downloadStore: downloads,
      downloadCoordinator: downloadCoordinator, client: client, now: { clock.now() })
    let itemDrains = CallRecorder<Bool>(label: "item drains")
    let items = try ItemProgressCoordinator(
      database: database,
      requestDrain: {
        await drain()
        itemDrains.record(true)
      }, now: { clock.now() })
    // The launch drains run in a task the engine keeps to itself. They end with this closure.
    let launchDrain = CallRecorder<Bool>(label: "launch drain")
    let shows = showRefresh(client: client, database: database, clock: clock)
    let engine = SyncEngine.make(
      client: client, database: database, diagnostics: NoOpDiagnosticsRecording(),
      appLifecycle: FakeAppLifecycle(), playback: coordinator, clock: clock, randomSource: { 0.5 },
      localSessionUploadDrain: {
        await upload()
        launchDrain.record(true)
      },
      podcastProgressHydration: PodcastProgressHydrationCoordinator(
        database: database, showRefresh: shows, now: { clock.now() }, randomSource: { 0.5 }))
    process = SimulatedProcess(
      link: link, database: database, scheduler: scheduler, coordinator: coordinator, drains: drains,
      items: items, itemDrains: itemDrains, resolutions: resolutions, engine: engine,
      shows: shows, clock: clock)
    await launchDrain.waitUntil(timeout: 30) { $0.isEmpty == false }
    await coordinator.recoverOpenSessions()
    await quiesce()
  }

  /// Ends the process: cuts its network, then closes its database and fails if the close did.
  /// Returns what the listening log holds, which dies with the connection.
  func kill() async throws -> SimulatedListeningLog {
    let ending = process!
    ending.link.cut()
    let log = try await SimulatedListeningLog.read(from: ending.database)
    try ending.database.dbWriter.close()
    scope.close(ending.database)
    await ending.engine.shutdown()
    await ending.coordinator.retireForAccountChange()
    return log
  }

  var hasDied: Bool { death.value != nil }

  /// Clears away a process that died during a request.
  func bury() async throws -> SimulatedDeath {
    let left = try #require(death.value).get()
    scope.close(process.database)
    await process.engine.shutdown()
    await process.coordinator.retireForAccountChange()
    return left
  }

  /// Returns once no background work this device started is still running.
  func quiesce() async {
    await process.coordinator.waitForDrainCompletion()
    await process.coordinator.onlineRecovery?.value
    await process.coordinator.waitForDrainCompletion()
  }

  // MARK: - Seeding

  private func seed() async throws {
    let database = try scope.open(at: databaseURL)
    let (uuid, url) = (clientUUID, config.baseURL.absoluteString)
    let accountID = try await database.writeAsync { db in
      var account = AccountRecord(
        clientUUID: uuid, serverBaseURL: url, serverUserId: Self.userID, serverVersion: "2.35.1")
      try account.insert(db)
      return account.id!
    }
    let isPodcast = titles.contains { $0.showID != nil }
    let libraryID = try await database.writeAsync { db in
      var library = LibraryRecord(
        accountId: accountID, serverLibraryId: FakeAudiobookshelfServer.libraryID,
        mediaType: isPodcast ? "podcast" : "book", name: "Simulated")
      try library.insert(db)
      return library.id!
    }
    if isPodcast { try await seedShow(in: database, accountID: accountID, libraryID: libraryID) }
    for book in titles {
      if isPodcast == false {
        _ = try await ItemDAO(database: database).upsertAsync(
          ItemRecord(
            accountId: accountID, libraryId: libraryID, serverItemId: book.id, mediaKind: "book",
            title: book.title, sortTitle: book.title.lowercased(), durationSeconds: book.duration))
      }
      if downloaded.contains(book.number) {
        let rows = try await database.readAsync { db in try Self.rows(of: book, in: db) }
        try completeDownload(of: book, rows: rows, accountID: accountID, database: database)
      }
    }
    scope.close(database)
  }

  /// The file arrives while the app runs, as `DownloadCoordinator` records it.
  func completeDownload(of book: SimulatedBook) async throws {
    let database = process.database
    let (rows, accountID) = try await database.readAsync { db in
      (try Self.rows(of: book, in: db), try #require(try AccountRecord.fetchOne(db)?.id))
    }
    try completeDownload(of: book, rows: rows, accountID: accountID, database: database)
    downloaded.insert(book.number)
  }

  private func completeDownload(
    of book: SimulatedBook, rows: SimulatedRows, accountID: Int64, database: AppDatabase
  ) throws {
    let fileID = book.onServer.fileID
    let store = try DownloadStore(database: database)
    let files = try DownloadFileStore(
      rootURL: downloadsURL, fileAttributes: InertFileAttributes(), downloadStore: store)
    let bytes = Int64(FakeAudiobookshelfServer.fileSize)
    let row = try store.enqueue(
      accountId: accountID, itemId: rows.item, podcastEpisodeId: rows.episode, serverFileIno: fileID, orderIndex: 0,
      destinationRelativePath: DownloadFileStore.destinationRelativePath(
        accountId: accountID, itemId: rows.item, podcastEpisodeId: rows.episode, orderIndex: 0,
        serverFileIno: fileID, mimeType: "audio/mpeg"),
      expectedBytes: bytes, expectedMimeType: "audio/mpeg", fileDurationSeconds: book.duration)
    let downloadID = try #require(row.id)
    _ = try store.transition(downloadId: downloadID, to: .downloading)
    let file = scope.url("transfer-\(index)")
    try Data(repeating: 0x41, count: Int(bytes)).write(to: file)
    _ = try files.completeTransfer(
      downloadId: downloadID, temporaryFileURL: file,
      response: DownloadTransferResponse(httpStatusCode: 200, mimeType: "audio/mpeg", contentLength: bytes))
  }

  // MARK: - Reading state

  /// 0 when the server has no row, which is where it would start.
  func serverPosition(of book: SimulatedBook) async -> Double {
    await server.rows[book.id]?.currentTime ?? 0
  }

  /// In the books' order.
  func state() async throws -> [SimulatedDeviceState] {
    try await Self.state(of: titles, in: process.database)
  }

  /// Read after every step of a history, so each query is SQL that SQLite compiles once. Building them
  /// through GRDB's query interface took more than half of a run.
  private static func state(
    of titles: [SimulatedBook], in database: AppDatabase
  ) async throws -> [SimulatedDeviceState] {
    try await database.readAsync { db in
      let states = try titles.map { try state(of: $0, in: db) }
      let queued = try Int.fetchOne(db.cachedStatement(sql: "SELECT COUNT(*) FROM outboxOperation")) ?? 0
      guard states.queued.count == queued else {
        let all = try OutboxOperationRecord.fetchAll(db)
        throw SimulationFailure(
          rule: .simulatorIsSound,
          detail: "the rules see \(states.queued) of \(all.map { "\($0.operationKind) \($0.entityKey)" })")
      }
      return states
    }
  }

  static func rows(of book: SimulatedBook, in db: Database) throws -> SimulatedRows {
    let item = try #require(
      try Int64.fetchOne(
        db.cachedStatement(sql: "SELECT id FROM item WHERE serverItemId = ?"), arguments: [book.libraryItemID]))
    guard let episodeID = book.episodeID else { return SimulatedRows(item: item, episode: nil) }
    let episode = try #require(
      try Int64.fetchOne(
        db.cachedStatement(sql: "SELECT id FROM podcastEpisode WHERE itemId = ? AND serverEpisodeId = ?"),
        arguments: [item, episodeID]))
    return SimulatedRows(item: item, episode: episode)
  }

  private static func state(of book: SimulatedBook, in db: Database) throws -> SimulatedDeviceState {
    let rows = try rows(of: book, in: db)
    let title: StatementArguments = ["item": rows.item, "episode": rows.episode]
    var state = SimulatedDeviceState()
    let progress = try db.cachedStatement(
      sql: """
        SELECT currentTime, ebookProgress, isFinished, serverProgressId FROM mediaProgress
        WHERE itemId = :item AND podcastEpisodeId IS :episode
        """)
    if let progress = try Row.fetchOne(progress, arguments: title) {
      state.position = progress["currentTime"]
      state.readingPosition = (progress["ebookProgress"] ?? 0) * book.duration
      state.isFinished = progress["isFinished"]
      state.serverProgressID = progress["serverProgressId"]
    }
    // A session's rows are keyed by the session, not the book.
    let operations = try db.cachedStatement(
      sql: """
        SELECT * FROM outboxOperation
        WHERE (entityKey = :entity AND podcastEpisodeId IS :episode) OR playbackSessionId IN (
          SELECT id FROM playbackSession WHERE itemId = :item AND podcastEpisodeId IS :episode)
        ORDER BY id
        """)
    state.queued = try OutboxOperationRecord.fetchAll(
      operations, arguments: title + ["entity": book.libraryItemID]
    ).map(SimulatedDeviceState.Queued.init)
    let conflicts = try db.cachedStatement(
      sql: "SELECT COUNT(*) FROM progressConflict WHERE itemId = :item AND podcastEpisodeId IS :episode")
    state.openConflicts = try Int.fetchOne(conflicts, arguments: title) ?? 0
    let sessions = try db.cachedStatement(
      sql: """
        SELECT listenedDeltaSeconds, isOffline, acknowledgedActivityAt, lastActivityAt FROM playbackSession
        WHERE itemId = :item AND podcastEpisodeId IS :episode AND listenedDeltaSeconds <> 0 ORDER BY id
        """)
    for session in try Row.fetchAll(sessions, arguments: title) {
      // A download keeps its whole sitting's listening after an upload the server took.
      if session["isOffline"], let sent = session["acknowledgedActivityAt"] as Date?,
        let last = session["lastActivityAt"] as Date?, last <= sent
      {
        continue
      }
      state.unsentListening += session["listenedDeltaSeconds"]
    }
    return state
  }
}

/// Listening that reached a session row, read from the database itself. The rules need to know what
/// was committed without asking the code under test.
struct SimulatedListeningLog: Sendable, Equatable {
  var committed: Double = 0
  /// Unsent time dropped because the server no longer had the session (SPEC §5). A save to a session
  /// already marked gone counts only when its listening began before the 404: anything heard later
  /// belonged in a replacement session, so losing it is a failure.
  var lostWithSession: Double = 0

  static func + (left: Self, right: Self) -> Self {
    Self(
      committed: left.committed + right.committed, lostWithSession: left.lostWithSession + right.lostWithSession)
  }

  /// Temporary triggers belong to the one writer connection, so every open installs them again.
  static func install(in database: AppDatabase) async throws {
    try await database.writeAsync { db in
      try db.execute(
        sql: """
          CREATE TEMP TABLE simulatedListening (kind TEXT NOT NULL, seconds REAL NOT NULL);
          CREATE TEMP TABLE simulatedGone (sessionId INTEGER PRIMARY KEY, at TEXT NOT NULL, late REAL NOT NULL);
          CREATE TEMP TRIGGER simulatedCommitted AFTER UPDATE ON main.playbackSession
          WHEN NEW.listenedDeltaSeconds + NEW.acknowledgedListenedSeconds
            > OLD.listenedDeltaSeconds + OLD.acknowledgedListenedSeconds + 0.000001
          BEGIN
            INSERT INTO simulatedListening VALUES ('committed',
              NEW.listenedDeltaSeconds + NEW.acknowledgedListenedSeconds
                - OLD.listenedDeltaSeconds - OLD.acknowledgedListenedSeconds);
          END;
          CREATE TEMP TRIGGER simulatedLost AFTER UPDATE ON main.playbackSession
          WHEN NEW.state = 'gone' AND OLD.state <> 'gone'
          BEGIN
            INSERT OR REPLACE INTO simulatedGone VALUES (NEW.id, NEW.updatedAt, 0);
            INSERT INTO simulatedListening VALUES ('lost', OLD.listenedDeltaSeconds);
          END;
          CREATE TEMP TRIGGER simulatedLateSave AFTER UPDATE ON main.playbackSession
          WHEN OLD.state = 'gone' AND NEW.listenedDeltaSeconds > OLD.listenedDeltaSeconds
          BEGIN
            UPDATE simulatedGone SET late = late + NEW.listenedDeltaSeconds - OLD.listenedDeltaSeconds
            WHERE sessionId = NEW.id
              AND (julianday(NEW.lastActivityAt) - julianday(at)) * 86400
                < NEW.listenedDeltaSeconds - OLD.listenedDeltaSeconds - 0.01;
          END;
          CREATE TEMP TRIGGER simulatedLateLost AFTER UPDATE ON main.playbackSession
          WHEN OLD.state = 'gone' AND NEW.state = 'gone'
            AND NEW.acknowledgedListenedSeconds = OLD.acknowledgedListenedSeconds
            AND NEW.listenedDeltaSeconds < OLD.listenedDeltaSeconds
          BEGIN
            INSERT INTO simulatedListening SELECT 'lost', MIN(late, OLD.listenedDeltaSeconds - NEW.listenedDeltaSeconds)
              FROM simulatedGone WHERE sessionId = NEW.id;
            UPDATE simulatedGone SET late = 0 WHERE sessionId = NEW.id;
          END;
          """)
    }
  }

  static func read(from database: AppDatabase) async throws -> Self {
    try await database.writeAsync { db in
      func total(_ kind: String) throws -> Double {
        try Double.fetchOne(
          db.cachedStatement(sql: "SELECT TOTAL(seconds) FROM simulatedListening WHERE kind = ?"), arguments: [kind])
          ?? 0
      }
      return Self(committed: try total("committed"), lostWithSession: try total("lost"))
    }
  }
}
