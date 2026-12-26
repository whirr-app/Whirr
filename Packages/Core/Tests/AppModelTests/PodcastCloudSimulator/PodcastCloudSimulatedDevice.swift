import ABSApi
import Foundation
import Persistence
import SyncEngine
import TestSupport

@testable import AppModel

/// What a device shows for one episode.
struct PodcastCloudShownState: Sendable, Equatable, CustomStringConvertible {
  var position: Double
  var finished: Bool
  var dismissed: Bool

  static let untouched = PodcastCloudShownState(position: 0, finished: false, dismissed: false)

  var description: String {
    "\(Int(position))\(finished ? " finished" : "")\(dismissed ? " dismissed" : "")"
  }
}

/// One iPhone or iPad with a followed show: the real store, player coordinator and cloud
/// coordinator over its own database. The database, keys and installation survive a kill; the
/// rest does not.
///
/// `PlaybackModel` needs a player, so what it and `PlaybackEventBridge` report is repeated here:
/// the phase before the tick that carries it, a last tick then `.closing` on a stop, a finish
/// stopping playback first, and a reset moving a live session back to the start.
final class PodcastCloudSimulatedDevice {
  static let feedURL = URL(string: "https://example.com/show.xml")!
  static let duration = 3_600.0
  /// The identity keys of the show's episodes, in the order an event numbers them.
  static let episodeKeys = ["guid:one", "guid:two"]
  private static let tickSeconds = 10.0
  private static let fence = PodcastCloudAccountFence(
    container: "iCloud.com.remoteconcern.whirr", environment: "development", zone: "PodcastState",
    iCloudUserRecordID: "_user", accountEpoch: 1)

  struct Loaded {
    let episode: Int
    var place: Double
    var isPlaying: Bool
  }

  let database: AppDatabase
  private let server: FakePodcastCloudServer
  private let keys: PodcastCloudRecordNameKeyBox
  private let anchor = FakePodcastCloudInstallationAnchor()
  private let store: RSSEpisodeStateStore

  private var cloud: PodcastCloudSyncCoordinator
  private var engine: FakePodcastCloudEngine
  private var player: RSSPlaybackCoordinator
  private(set) var loaded: Loaded?

  init(number: Int, server: FakePodcastCloudServer, key: PodcastCloudRecordNameKey) async throws {
    let database = try AppDatabase.inMemory()
    self.database = database
    self.server = server
    keys = PodcastCloudRecordNameKeyBox(key)
    store = RSSEpisodeStateStore(database: database)
    let process = Self.process(database: database, keys: keys, server: server)
    (cloud, engine, player) = process
    // Fixed, because two stamps made in the same millisecond settle by it.
    let identity = UUID(uuidString: "00000000-0000-4000-8000-00000000000\(number + 1)")!
    _ = try await PodcastCloudInstallationStore(
      database: database, anchor: anchor, newIdentity: { identity }
    ).clock()
    try await enableCloud()
  }

  private static func process(
    database: AppDatabase, keys: PodcastCloudRecordNameKeyBox, server: FakePodcastCloudServer
  ) -> (PodcastCloudSyncCoordinator, FakePodcastCloudEngine, RSSPlaybackCoordinator) {
    let tracker = RSSActivePlaybackTracker()
    let now: @Sendable () -> Date = { [server] in server.now }
    let cloud = PodcastCloudSyncCoordinator(
      database: database, applier: PodcastCloudProjectingApplier(recordNameKeys: keys, now: now),
      recordNameKeys: keys, now: now, cloudPlayback: { tracker.cloudPlayback },
      monotonic: PodcastCloudMonotonicSource(nowMilliseconds: { [server] in
        Int64((server.now.timeIntervalSince1970 * 1000).rounded(.down))
      }))
    let episodes = RSSEpisodeStore(database: database)
    let player = RSSPlaybackCoordinator(
      episodeStore: episodes, stateStore: RSSEpisodeStateStore(database: database),
      durationResolver: RSSEpisodeDurationResolver(
        episodeStore: episodes, loader: NoOpEnclosureDurationLoading()),
      activePlaybackTracker: tracker, feedStore: RSSFeedStore(database: database),
      credentialStore: InMemoryFeedCredentialStore(), now: now)
    return (cloud, FakePodcastCloudEngine(server: server, handler: cloud), player)
  }

  private func enableCloud() async throws {
    await cloud.attach(engine)
    guard
      case .resolved(let resolution) = try await PodcastCloudInstallationResolver.resolve(
        database: database, anchor: anchor)
    else { throw PodcastCloudSimulationFailure(rule: .soundness, detail: "no installation") }
    try await cloud.enable(resolution: resolution, fence: Self.fence)
  }

  /// The process dies: what the player had not saved goes with it.
  func kill() async throws {
    await engine.stop()
    loaded = nil
    (cloud, engine, player) = Self.process(database: database, keys: keys, server: server)
    try await enableCloud()
  }

  // MARK: - The show

  func follow() async throws {
    _ = try await RSSFeedStore(database: database).subscribe(
      feedURL: Self.feedURL, title: "Show", author: "Host", synopsis: nil, artworkURL: nil,
      subscribedAt: server.now)
  }

  func refresh() async throws {
    guard let feedID = try await feedID() else { return }
    _ = try await RSSEpisodeStore(database: database).applyRefresh(
      feedId: feedID,
      episodes: Self.episodeKeys.map {
        RSSEpisodeUpsert(
          identityKey: $0, guid: $0, title: $0,
          enclosureURL: URL(string: "https://example.com/\($0.dropFirst(5)).mp3")!,
          enclosureType: "audio/mpeg", durationSeconds: Self.duration)
      })
    await cloud.feedRefreshCommitted(feedId: feedID)
  }

  private func feedID() async throws -> Int64? {
    try await database.readAsync { db in try RSSFeedRecord.fetchAll(db, sql: "SELECT * FROM rssFeed").first?.id }
  }

  private func rowID(_ episode: Int) async throws -> Int64? {
    try await database.readAsync { db in
      try RSSEpisodeRecord.fetchAll(
        db, sql: "SELECT * FROM rssEpisode WHERE identityKey = ?",
        arguments: [Self.episodeKeys[episode]]
      ).first?.id
    }
  }

  func has(_ episode: Int) async throws -> Bool { try await rowID(episode) != nil }

  /// `nil` until the device has a place, or the episode itself.
  func shown(_ episode: Int) async throws -> PodcastCloudShownState? {
    guard let row = try await rowID(episode), let state = try await store.fetchState(episodeId: row)
    else { return nil }
    return PodcastCloudShownState(
      position: state.position, finished: state.finished, dismissed: state.hideFromContinueListening)
  }

  // MARK: - Listening

  func play(_ episode: Int) async throws {
    if loaded?.episode == episode {
      guard loaded?.isPlaying == false else { return }
    } else {
      guard try await rowID(episode) != nil, let feedID = try await feedID(),
        let item = PodcastSourceIdentity.rss(feedId: feedID)?.itemId
      else { return }
      if loaded != nil { try await close() }
      let prepared = try await player.startSession(
        itemID: item, episodeID: Self.episodeKeys[episode])
      // The app replays a finished episode from the start.
      let restarts = try await shown(episode)?.finished == true
      loaded = Loaded(episode: episode, place: restarts ? 0 : prepared.startPosition, isPlaying: false)
      itemID = item
    }
    loaded?.isPlaying = true
    await player.notifyPlaybackPhase(.playing)
    await tick()
  }

  private var itemID = ""

  func listen(seconds: Int) async throws {
    var left = Double(seconds)
    while left > 0, let current = loaded, current.isPlaying {
      let heard = min(Self.tickSeconds, left, Self.duration - current.place)
      server.advance(by: heard)
      loaded?.place += heard
      left -= heard
      guard current.place + heard < Self.duration else {
        await player.notifyPlaybackPhase(.stopped)
        await tick(heard: heard, isFinished: true)
        await stopSession()
        return
      }
      await tick(heard: heard)
    }
  }

  func seek(to place: Int) async {
    guard loaded != nil else { return }
    loaded?.place = Double(place)
    await player.notifyPlaybackPhase(.buffering)
    await tick(isSeek: true)
    let isPlaying = loaded?.isPlaying == true
    await player.notifyPlaybackPhase(isPlaying ? .playing : .paused)
    await tick()
    if isPlaying == false { await player.notifyImmediateSyncTrigger(.paused) }
    await player.notifyImmediateSyncTrigger(.seekCompleted)
  }

  func pause() async {
    guard loaded?.isPlaying == true else { return }
    loaded?.isPlaying = false
    await player.notifyPlaybackPhase(.paused)
    await tick()
    await player.notifyImmediateSyncTrigger(.paused)
  }

  func close() async throws {
    guard loaded != nil else { return }
    await tick()
    await stopSession()
  }

  private func stopSession() async {
    await player.notifyImmediateSyncTrigger(.closing)
    try? await player.stopSession()
    loaded = nil
  }

  private func tick(heard: Double = 0, isFinished: Bool = false, isSeek: Bool = false) async {
    guard let loaded else { return }
    await player.recordProgressTick(
      itemID: itemID, episodeID: Self.episodeKeys[loaded.episode], currentTime: loaded.place,
      listenedDelta: heard, isFinished: isFinished, isSeek: isSeek)
  }

  // MARK: - What a listener asks for

  func finish(_ episode: Int) async throws {
    guard let row = try await rowID(episode) else { return }
    if loaded?.episode == episode { try await close() }
    _ = try await store.setFinished(episodeId: row, finished: true, now: server.now)
  }

  func reset(_ episode: Int) async throws {
    guard let row = try await rowID(episode) else { return }
    _ = try await store.resetProgress(episodeId: row, now: server.now)
    if loaded?.episode == episode { await seek(to: 0) }
  }

  func dismiss(_ episode: Int) async throws {
    guard let row = try await rowID(episode) else { return }
    _ = try await store.setHiddenFromContinueListening(episodeId: row, isHidden: true, now: server.now)
  }

  // MARK: - iCloud

  /// The app stamps its edits about two seconds after each, connection or not.
  func publish() async { await cloud.publishLocalChanges() }

  func send(dying: Bool = false) async throws {
    if dying { engine.crash(at: .afterServerWrite) }
    try await cloud.sendPendingChanges()
  }

  func fetch(dying: Bool = false) async throws {
    if dying { engine.crash(at: .afterFetchedChanges) }
    try await engine.fetchChanges()
  }

  func hasPendingWork() async throws -> Bool {
    let namespace = try PodcastCloudSyncCoordinator.namespace(for: Self.fence)
    return try await PodcastCloudTransportStore(database: database)
      .outstandingWork(namespace: namespace).isEmpty == false
  }
}
