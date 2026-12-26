import Foundation
import GRDB
import Persistence
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

/// A restored place meets a second device.
extension PodcastBackupRestoreJourneyTests {
  enum Later: CaseIterable {
    case listens, finishes, resets

    var place: Double {
      switch self {
      case .listens: 720
      case .finishes: 3_600
      case .resets: 0
      }
    }
  }

  /// When B's later action reaches iCloud, against A's restore of a file four minutes in.
  enum Delivery: CaseIterable {
    /// B sends after A has previewed the file and before A confirms.
    case beforeConfirm
    /// B is offline until A has restored and sent.
    case afterRestore
    /// Likewise, and A's app dies after the restore commits and before sync stamps it.
    case afterRestoreAndKill
  }

  /// A is a clean installation restoring a file exported at minute four; B acts later. Whatever the
  /// order, both end on what B did: a restored place carries the date it was heard, not the date
  /// it was restored.
  @Test(arguments: Later.allCases, Delivery.allCases)
  func theLaterActionElsewhereBeatsARestoredPlace(later: Later, delivery: Delivery) async throws {
    let server = FakePodcastCloudServer()
    let keyring = SharedPodcastCloudKeyring()
    let b = try Runtime.Device(server: server, keyring: keyring)
    defer { b.running.cancel() }
    try await b.subscribe()
    let bEpisode = try await b.addEpisode()
    let file = try await Self.fileAtMinuteFour(at: server.now)
    if later == .resets {
      // iCloud holds an earlier place for the reset to undo. A reset of listening it never heard of
      // is not published, so any older place from elsewhere stands.
      _ = try await RSSEpisodeStateStore(database: b.database).recordTick(
        episodeId: bEpisode, position: 120, finished: false, capturedSequence: 0,
        now: server.now.addingTimeInterval(-600))
    }
    #expect(b.consent.grant())
    await Self.syncIsUp(on: b)

    var a = try Runtime.Device(server: server, keyring: keyring)
    #expect(a.consent.grant())
    await Self.syncIsUp(on: a)
    // The show itself is exchanged first. A restore that adds a show the device has yet to fetch
    // can stamp its places late.
    try await Self.settle([b, a], server: server)
    #expect(try await a.feedCount() == 1, "the show reached A before the restore")

    b.network.set(.offline)
    server.advance(by: 600)
    try await Self.act(later, on: b, episode: bEpisode, at: server.now)
    // A setting the file knows nothing of, changed on B as well.
    let bFeed = try #require(try await b.feedID())
    try await RSSFeedSettingsStore(database: b.database).setKeepLatestOverride(feedId: bFeed, count: 9)
    server.advance(by: 600)

    let model = Self.model(for: a)
    await model.read(file)
    if delivery == .beforeConfirm {
      b.network.set(.online)
      try await b.runtime.syncNow()
      server.advance(by: 60)
    }
    if delivery == .afterRestoreAndKill {
      // Sync has fetched, so the preflight is met; it then stops before the restore commits,
      // which leaves nothing alive to stamp it.
      try await a.runtime.syncNow()
      a = try await Self.relaunched(a, server: server, keyring: keyring) { database in
        let service = NativePodcastBackupRestoreService(database: database)
        _ = try await service.restore(try await service.read(file))
      }
    } else {
      await model.confirm()
      guard case .finished = model.phase else {
        Issue.record("expected finished, got \(model.phase)")
        return
      }
    }
    defer { a.running.cancel() }
    server.advance(by: 60)
    try await a.runtime.syncNow()
    if delivery != .beforeConfirm {
      #expect(try await Self.shown(on: a)?.position == 240, "the restored place stands until B is heard")
    }
    #expect(try await NativePodcastBackupReader(database: a.database).contents().showOrderMode == "custom")
    b.network.set(.online)
    try await Self.settle([a, b], server: server)

    for device in [a, b] {
      let state = try #require(try await Self.shown(on: device))
      #expect(state.finished == (later == .finishes))
      if later != .finishes { #expect(state.position == later.place) }
      let feed = try #require(try await device.feedID())
      #expect(try await RSSFeedSettingsStore(database: device.database).settings(feedId: feed)?.keepLatest == 9)
    }
  }

  /// With nothing later anywhere, the restored place is the one both devices show, even if A's app
  /// died before sending it.
  @Test(arguments: [false, true])
  func aRestoredPlaceReachesAnotherDeviceThatHasNone(killed: Bool) async throws {
    let server = FakePodcastCloudServer()
    let keyring = SharedPodcastCloudKeyring()
    let b = try Runtime.Device(server: server, keyring: keyring)
    defer { b.running.cancel() }
    try await b.subscribe()
    try await b.addEpisode()
    let file = try await Self.fileAtMinuteFour(at: server.now)
    var a = try Runtime.Device(server: server, keyring: keyring)
    #expect(b.consent.grant() && a.consent.grant())
    await Self.syncIsUp(on: b)
    await Self.syncIsUp(on: a)
    server.advance(by: 600)
    if killed {
      try await a.runtime.syncNow()
      a = try await Self.relaunched(a, server: server, keyring: keyring) { database in
        let service = NativePodcastBackupRestoreService(database: database)
        _ = try await service.restore(try await service.read(file))
      }
    } else {
      let model = Self.model(for: a)
      await model.read(file)
      await model.confirm()
    }
    defer { a.running.cancel() }
    try await Self.settle([a, b], server: server)
    #expect(try await Self.shown(on: a)?.position == 240)
    #expect(try await Self.shown(on: b)?.position == 240)
  }

  private static func fileAtMinuteFour(at date: Date) async throws -> Data {
    let source = try AppDatabase.inMemory()
    let feeds = RSSFeedStore(database: source)
    _ = try await feeds.subscribe(
      feedURL: Runtime.feedURL, title: "Show", author: nil, synopsis: nil, artworkURL: nil, subscribedAt: date)
    let episode = try await source.writeAsync { db -> Int64 in
      try db.execute(
        sql: """
          INSERT INTO rssEpisode (feedId, identityKey, guid, title, enclosureURL, lastSeenGeneration)
          SELECT id, 'guid:ep1', 'ep1', 'Episode', 'https://example.com/ep1.mp3', 0 FROM rssFeed
          """)
      return db.lastInsertedRowID
    }
    _ = try await RSSEpisodeStateStore(database: source).recordTick(
      episodeId: episode, position: 240, finished: false, capturedSequence: 0, now: date)
    let feedID = try #require(try await feeds.fetchFeeds().first?.id)
    try await feeds.replaceCustomOrder(feedIds: [feedID])
    return try await NativePodcastBackupExporter(database: source).exportBackup(at: date).data
  }

  private static func act(_ later: Later, on device: Runtime.Device, episode: Int64, at date: Date) async throws {
    let store = RSSEpisodeStateStore(database: device.database)
    switch later {
    case .listens:
      _ = try await store.recordTick(
        episodeId: episode, position: 720, finished: false, capturedSequence: 0, now: date)
    case .finishes: _ = try await store.setFinished(episodeId: episode, finished: true, now: date)
    case .resets: _ = try await store.resetProgress(episodeId: episode, now: date)
    }
  }

  /// The app dies: its store as it stood is all that is left. `whileDead` writes to that, and the
  /// same installation opens it again. A copy, because ending the first runtime in an orderly way
  /// would let it finish work a killed one never does.
  private static func relaunched(
    _ device: Runtime.Device, server: FakePodcastCloudServer, keyring: SharedPodcastCloudKeyring,
    whileDead: (AppDatabase) async throws -> Void
  ) async throws -> Runtime.Device {
    let left = try AppDatabase.inMemory()
    try device.database.dbWriter.backup(to: left.dbWriter)
    device.network.set(.offline)
    device.running.cancel()
    try await whileDead(left)
    let next = try Runtime.Device(
      database: left, server: server, keyring: keyring, epochs: device.epochs.load(), anchor: device.anchor,
      lastSync: device.lastSync)
    #expect(next.consent.grant())
    await syncIsUp(on: next)
    return next
  }

  /// Exchanges until a full round saves nothing.
  private static func settle(_ devices: [Runtime.Device], server: FakePodcastCloudServer) async throws {
    for _ in 0..<12 {
      let before = server.saveCount
      for device in devices { try await device.runtime.syncNow() }
      if server.saveCount == before { return }
    }
    Issue.record("the devices never stopped exchanging changes")
  }

  private static func shown(on device: Runtime.Device) async throws -> RSSEpisodeStateRecord? {
    let id = try await device.database.readAsync { db in
      try Int64.fetchOne(db, sql: "SELECT id FROM rssEpisode WHERE guid = 'ep1'")
    }
    guard let id else { return nil }
    return try await device.state(id)
  }
}
