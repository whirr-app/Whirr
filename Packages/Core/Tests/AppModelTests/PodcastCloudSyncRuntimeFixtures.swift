import Foundation
import GRDB
import Persistence
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

extension PodcastCloudSyncRuntimeTests {
  /// One device: a real runtime over its own database, on the shared fake cloud.
  struct Device {
    let database: AppDatabase
    let consent: PodcastCloudSyncConsentStore
    let account: FakePodcastCloudAccount
    let epochs: MemoryPodcastCloudEpochs
    let lastSync: MemoryLastSync
    let anchor: FakePodcastCloudInstallationAnchor
    let relay = PodcastCloudRefreshRelay()
    let backgroundTime = RecordingPodcastCloudBackgroundTime()
    let runtime: PodcastCloudSyncRuntime
    let network = PodcastCloudNetworkSwitch()
    /// Hold it to act while a session's engine is being made.
    let engineMaking = TestGate<Void>(label: "engine making", ignoresCancellation: true)
    let running: Task<Void, Never>

    init(
      database: AppDatabase? = nil, server: FakePodcastCloudServer, keyring: SharedPodcastCloudKeyring,
      account: PodcastCloudAccountState = .available(userRecordID: "_user"),
      epochs: PodcastCloudAccountEpochState = .initial, destinationReady: Bool = true,
      anchor: FakePodcastCloudInstallationAnchor = FakePodcastCloudInstallationAnchor(),
      lastSync: MemoryLastSync = MemoryLastSync(),
      cloudPlayback: @escaping @Sendable () -> PodcastCloudPlayback = { .idle },
      sessions: PodcastCloudCoordinatorWitness? = nil
    ) throws {
      self.database = try database ?? AppDatabase.inMemory()
      self.anchor = anchor
      self.lastSync = lastSync
      consent = PodcastCloudSyncConsentStore(
        defaults: MemoryPodcastCloudConsentDefaults(), identity: FixedInstallIdentity())
      self.account = FakePodcastCloudAccount(account)
      self.epochs = MemoryPodcastCloudEpochs(epochs)
      runtime = PodcastCloudSyncRuntime(
        database: self.database, anchor: anchor, consent: consent,
        destinationReady: destinationReady, destination: PodcastCloudSyncRuntimeTests.destination,
        account: self.account, epochs: self.epochs, lastSync: lastSync, refreshRelay: relay,
        backgroundTime: backgroundTime,
        debounce: .zero,
        now: { [server] in server.now },
        cloudPlayback: cloudPlayback,
        makeKeyringStore: { keyring },
        makeEngine: { [network, engineMaking] coordinator in
          sessions?.saw(coordinator)
          await engineMaking.pass()
          return SwitchedPodcastCloudEngine(
            base: FakePodcastCloudEngine(server: server, handler: coordinator), handler: coordinator,
            network: network)
        })
      running = Task { [runtime] in await runtime.run() }
    }

    func subscribe() async throws {
      _ = try await RSSFeedStore(database: database).subscribe(
        feedURL: PodcastCloudSyncRuntimeTests.feedURL, title: "Show", author: nil, synopsis: nil,
        artworkURL: nil, subscribedAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    func feedCount() async throws -> Int {
      try await database.readAsync { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM rssFeed") ?? 0 }
    }

    func feedID() async throws -> Int64? {
      try await database.readAsync { db in try Int64.fetchOne(db, sql: "SELECT id FROM rssFeed LIMIT 1") }
    }

    /// Support for the active-episode check: an episode this device's copy of the feed describes,
    /// mirroring `PodcastCloudEntitySyncTests.Device.addEpisode` since the runtime harness has no
    /// episode helper of its own.
    @discardableResult
    func addEpisode(_ guid: String = "ep1") async throws -> Int64 {
      let feedId = try #require(try await feedID())
      let episodeId = try await database.writeAsync { db -> Int64 in
        try db.execute(
          sql: """
            INSERT INTO rssEpisode (feedId, identityKey, guid, title, enclosureURL, lastSeenGeneration)
            VALUES (?, ?, ?, 'Episode', ?, 0)
            """, arguments: [feedId, "guid:\(guid)", guid, "https://example.com/\(guid).mp3"])
        return db.lastInsertedRowID
      }
      await relay.feedRefreshCommitted(feedId: feedId)
      return episodeId
    }

    func state(_ episodeId: Int64) async throws -> RSSEpisodeStateRecord? {
      try await RSSEpisodeStateStore(database: database).fetchState(episodeId: episodeId)
    }
  }
}

// MARK: - Fakes

final class RecordingPodcastCloudBackgroundTime: PodcastCloudBackgroundTimeGranting, @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  var runs: Int { lock.withLock { count } }

  func run(_ work: @escaping @Sendable () async -> Void) async {
    lock.withLock { count += 1 }
    await work()
  }
}

final class FakePodcastCloudAccount: PodcastCloudAccountReading, @unchecked Sendable {
  private let lock = NSLock()
  private var state: PodcastCloudAccountState
  /// Hold it to act while a start is reading the account.
  let reads = TestGate<Void>(label: "iCloud account read", ignoresCancellation: true)

  init(_ state: PodcastCloudAccountState) { self.state = state }

  func set(_ state: PodcastCloudAccountState) {
    lock.lock()
    self.state = state
    lock.unlock()
  }

  func currentAccount() async -> PodcastCloudAccountState {
    await reads.pass()
    return lock.withLock { state }
  }
}

final class MemoryPodcastCloudEpochs: PodcastCloudAccountEpochStoring, @unchecked Sendable {
  private let lock = NSLock()
  private var state: PodcastCloudAccountEpochState

  init(_ state: PodcastCloudAccountEpochState) { self.state = state }

  func load() -> PodcastCloudAccountEpochState {
    lock.lock()
    defer { lock.unlock() }
    return state
  }

  func save(_ state: PodcastCloudAccountEpochState) {
    lock.lock()
    self.state = state
    lock.unlock()
  }
}

final class MemoryLastSync: PodcastCloudLastSyncStoring, @unchecked Sendable {
  private let lock = NSLock()
  private var date: Date?

  func load() -> Date? {
    lock.lock()
    defer { lock.unlock() }
    return date
  }

  func save(_ date: Date?) {
    lock.lock()
    self.date = date
    lock.unlock()
  }
}

/// The account's keyring record, shared by every device on the account.
actor SharedPodcastCloudKeyring: PodcastCloudKeyringStore {
  private var stored: Data?
  private var isReachable = true
  /// Hold it to act while a session is waiting for the key.
  nonisolated let fetches = TestGate<Void>(label: "keyring fetch", ignoresCancellation: true)

  func setReachable(_ reachable: Bool) { isReachable = reachable }

  func fetchKeyring() async throws -> PodcastCloudKeyringFetch {
    await fetches.pass()
    guard isReachable else { throw URLError(.notConnectedToInternet) }
    return stored.map { .present(recordNameKey: $0) } ?? .absent
  }

  func saveNewKeyring(_ key: PodcastCloudRecordNameKey) async throws -> PodcastCloudKeyringSave {
    if let stored { return .serverRecordChanged(recordNameKey: stored) }
    stored = key.bytes
    return .saved
  }
}

struct FixedInstallIdentity: DeviceInstallIdentity {
  func currentToken() -> DeviceInstallTokenRead { .token("install") }
}

final class MemoryPodcastCloudConsentDefaults: PodcastCloudSyncConsentDefaults, @unchecked Sendable {
  private let lock = NSLock()
  private var values: [String: Any] = [:]

  func boolValue(forKey key: String) -> Bool? { read(key) as? Bool }
  func setBoolValue(_ value: Bool, forKey key: String) { write(key, value) }
  func stringValue(forKey key: String) -> String? { read(key) as? String }
  func setStringValue(_ value: String, forKey key: String) { write(key, value) }
  func removeValue(forKey key: String) { write(key, nil) }

  private func read(_ key: String) -> Any? {
    lock.lock()
    defer { lock.unlock() }
    return values[key]
  }

  private func write(_ key: String, _ value: Any?) {
    lock.lock()
    values[key] = value
    lock.unlock()
  }
}

/// Sees each session's coordinator without keeping it.
final class PodcastCloudCoordinatorWitness: @unchecked Sendable {
  private let lock = NSLock()
  private weak var latest: PodcastCloudSyncCoordinator?
  private var count = 0

  func saw(_ coordinator: PodcastCloudSyncCoordinator) {
    lock.withLock {
      latest = coordinator
      count += 1
    }
  }

  var started: Int { lock.withLock { count } }
  var alive: Bool { lock.withLock { latest != nil } }
  var current: PodcastCloudSyncCoordinator? { lock.withLock { latest } }
}

/// Whether a device reaches iCloud, for `SwitchedPodcastCloudEngine`.
final class PodcastCloudNetworkSwitch: @unchecked Sendable {
  enum Reach: Sendable {
    case online
    /// Every fetch and send throws, as `CKSyncEngine` does with no connection.
    case offline
    /// A fetch completes and a send throws.
    case sendsFail
    /// The fetch returns, having reported that the podcast zone's own fetch failed.
    case zoneFetchFails
  }

  private let lock = NSLock()
  private var current = Reach.online
  private var refusesToStart = false

  /// Makes the engine's own start throw, as a failed `enable` does.
  var startFails: Bool {
    get { lock.withLock { refusesToStart } }
    set { lock.withLock { refusesToStart = newValue } }
  }

  var reach: Reach { lock.withLock { current } }
  func set(_ reach: Reach) { lock.withLock { current = reach } }
}

/// The fake engine with a connection a test can take away.
final class SwitchedPodcastCloudEngine: PodcastCloudSyncing, @unchecked Sendable {
  private let base: FakePodcastCloudEngine
  private weak let handler: (any PodcastCloudSyncHandling)?
  private let network: PodcastCloudNetworkSwitch

  init(
    base: FakePodcastCloudEngine, handler: any PodcastCloudSyncHandling, network: PodcastCloudNetworkSwitch
  ) {
    self.base = base
    self.handler = handler
    self.network = network
  }

  func start(_ activation: PodcastCloudActivation) async throws {
    if network.startFails { throw URLError(.cannotConnectToHost) }
    try await base.start(activation)
  }
  func schedule(_ work: PodcastCloudPendingWork) async { await base.schedule(work) }
  func deleteZone() async throws { try await base.deleteZone() }
  func stop() async { await base.stop() }

  func fetchChanges() async throws {
    switch network.reach {
    case .online, .sendsFail: try await base.fetchChanges()
    case .offline: throw URLError(.notConnectedToInternet)
    case .zoneFetchFails: await handler?.handle(.fetchCompleted(succeeded: false))
    }
  }

  func sendChanges() async throws {
    switch network.reach {
    case .online, .zoneFetchFails: try await base.sendChanges()
    case .offline, .sendsFail: throw URLError(.notConnectedToInternet)
    }
  }
}
