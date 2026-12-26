import Foundation
import GRDB
import Persistence
import TestSupport
import Testing

@testable import SyncEngine

/// Native-podcast episode state that must settle on the newer value, driven through the production
/// pipeline with the fleet harness `PodcastCloudEntitySyncTests` defines. Nothing writes a cloud
/// record by hand.
@Suite struct PodcastCloudAuditTests {
  typealias Device = PodcastCloudEntitySyncTests.Device
  typealias Sync = PodcastCloudEntitySyncTests

  let key = PodcastCloudRecordNameKey.mint()

  /// B's copy of the feed keys the episode differently, so each device names its record
  /// differently. Concurrent edits: A ticks to 100, B (later) to 1200. Each then fetches the
  /// other's record. Both must end on the later edit.
  @Test func differentlyKeyedDevicesConvergeOnTheLaterConcurrentEdit() async throws {
    let server = FakePodcastCloudServer()
    let a = try await Device.make(key: key, server: server)
    let b = try await Device.make(key: key, server: server)
    try await a.subscribe()
    let aEpisode = try await a.addEpisode()
    try await Sync.settle([a, b])
    let bEpisode = try await b.addEpisode(identityKey: "enclosure:https://example.com/ep1.mp3")
    try await Sync.settle([a, b])

    server.advance(by: 10)
    _ = try await RSSEpisodeStateStore(database: a.database).recordTick(
      episodeId: aEpisode, position: 100, finished: false, capturedSequence: 0, now: a.now)
    await a.coordinator.publishLocalChanges()
    server.advance(by: 10)
    _ = try await RSSEpisodeStateStore(database: b.database).recordTick(
      episodeId: bEpisode, position: 1_200, finished: false, capturedSequence: 0, now: b.now)
    await b.coordinator.publishLocalChanges()
    try await Sync.settle([a, b])

    #expect(try await a.state(aEpisode)?.position == 1_200, "A converges on the later edit")
    #expect(try await b.state(bEpisode)?.position == 1_200, "B keeps the later edit")
    try await Sync.expectQuiet([a, b], server: server)
  }

  /// The older value is an explicit action (a reset) and reaches the other device last.
  /// A resets, B (later) finishes. B sends first, A sends and fetches B's finish, and only then
  /// does B fetch A's older reset, which it holds under another record name.
  @Test func anOlderExplicitResetArrivingLastDoesNotUndoALaterFinishUnderAnotherName() async throws {
    let server = FakePodcastCloudServer()
    let a = try await Device.make(key: key, server: server)
    let b = try await Device.make(key: key, server: server)
    try await a.subscribe()
    let aEpisode = try await a.addEpisode()
    try await Sync.settle([a, b])
    let bEpisode = try await b.addEpisode(identityKey: "enclosure:https://example.com/ep1.mp3")
    _ = try await RSSEpisodeStateStore(database: a.database).recordTick(
      episodeId: aEpisode, position: 600, finished: false, capturedSequence: 0, now: a.now)
    try await Sync.settle([a, b])
    #expect(try await b.state(bEpisode)?.position == 600, "precondition: both hold the same listening")

    server.advance(by: 10)
    _ = try await RSSEpisodeStateStore(database: a.database).resetProgress(episodeId: aEpisode, now: a.now)
    await a.coordinator.publishLocalChanges()
    server.advance(by: 10)
    _ = try await RSSEpisodeStateStore(database: b.database).setFinished(
      episodeId: bEpisode, finished: true, now: b.now)
    await b.coordinator.publishLocalChanges()

    try await b.coordinator.syncNow()  // B's finish reaches the server first.
    try await a.coordinator.syncNow()  // A sends its older reset and fetches B's finish.
    try await b.coordinator.syncNow()  // B fetches A's older reset last.
    try await Sync.settle([a, b])

    #expect(try await a.state(aEpisode)?.finished == true, "A converges on the later finish")
    #expect(try await b.state(bEpisode)?.finished == true, "B keeps the later finish")
    try await Sync.expectQuiet([a, b], server: server)
  }

  /// A fresh device whose registry already holds B's newer finish (the episode not yet in its
  /// catalogue) restores an older backup. The backup must not override the fleet's finish.
  @Test(arguments: [false, true])
  func restoreYieldsToCloudUnlessEditedBeforeDrain(edit: Bool) async throws {
    let server = FakePodcastCloudServer()
    let a = try await Device.make(key: key, server: server)
    let b = try await Device.make(key: key, server: server)
    try await a.subscribe()
    let aEpisode = try await a.addEpisode()
    try await Sync.settle([a, b])
    let bEpisode = try await b.addEpisode()
    let oldDate = server.now.addingTimeInterval(-86_400)
    server.advance(by: 10)
    _ = try await RSSEpisodeStateStore(database: a.database).setFinished(
      episodeId: aEpisode, finished: true, now: a.now)
    try await Sync.settle([a, b])

    #expect(try await b.state(bEpisode)?.finished == true, "precondition: the finish reached B")

    // A fresh device: sync delivers the show and the finish, but its catalogue has no episodes yet.
    let c = try await Device.make(key: key, server: server)
    try await Sync.settle([a, b, c])
    #expect(try await c.feedID() != nil, "C follows the show")

    let backup = NativePodcastBackupContents(
      globalSettings: NativePodcastSettingsRecord(), showOrderMode: "alphabetical",
      feeds: [
        .init(
          feedURL: Sync.feedURL.absoluteString, title: "Show", author: "Host", subscribedAt: oldDate,
          customSortIndex: nil, settings: nil)
      ],
      episodes: [
        .init(
          feedURL: Sync.feedURL.absoluteString, identityKey: "guid:ep1", alternateIdentityKey: nil, guid: "ep1",
          enclosureURL: "https://example.com/ep1.mp3", title: "Episode", publishedAt: nil, duration: nil,
          state: .init(position: 500, finished: false, dismissed: false, updatedAt: oldDate), savedAt: nil)
      ],
      bookmark: nil, followedGenerations: [:])
    _ = try await NativePodcastBackupRestorer(database: c.database).restore(backup)
    let cEpisode = try #require(
      try await c.database.readAsync { db in try Int64.fetchOne(db, sql: "SELECT id FROM rssEpisode") })
    if edit {
      _ = try await RSSEpisodeStateStore(database: c.database).resetProgress(
        episodeId: cEpisode, now: server.now.addingTimeInterval(-60))
    }
    server.advance(by: 10)
    try await Sync.settle([a, b, c])

    #expect(try await a.state(aEpisode)?.finished == !edit)
    #expect(try await b.state(bEpisode)?.finished == !edit)
    #expect(try await c.state(cEpisode)?.finished == !edit)
    try await Sync.expectQuiet([a, b, c], server: server)
  }

  /// A live edit is never a restore: B's wall clock runs a minute behind the finish it has just
  /// accepted, and its unfinish a moment later still publishes and wins.
  @Test func aLiveEditOnASlowClockStillWinsOverAnAcceptedFinish() async throws {
    let server = FakePodcastCloudServer()
    let a = try await Device.make(key: key, server: server)
    let b = try await Device.make(key: key, server: server)
    try await a.subscribe()
    let aEpisode = try await a.addEpisode()
    try await Sync.settle([a, b])
    let bEpisode = try await b.addEpisode()
    server.advance(by: 120)
    _ = try await RSSEpisodeStateStore(database: a.database).setFinished(
      episodeId: aEpisode, finished: true, now: a.now)
    try await Sync.settle([a, b])
    #expect(try await b.state(bEpisode)?.finished == true, "precondition: B accepted the finish")

    let slow = b.now.addingTimeInterval(-60)
    _ = try await RSSEpisodeStateStore(database: b.database).setFinished(
      episodeId: bEpisode, finished: false, now: slow)
    try await Sync.settle([a, b])

    #expect(try await b.state(bEpisode)?.finished == false, "B's live unfinish is not projected over")
    #expect(try await a.state(aEpisode)?.finished == false, "the unfinish reaches A")
    try await Sync.expectQuiet([a, b], server: server)
  }

  @Test func aCrossNameStampCollisionRemainsUnresolved() async throws {
    let server = FakePodcastCloudServer()
    let device = try await Device.make(key: key, server: server)
    try await device.subscribe()
    let episode = try await device.addEpisode()
    _ = try await RSSEpisodeStateStore(database: device.database).recordTick(
      episodeId: episode, position: 500, finished: false, capturedSequence: 0, now: device.now)
    try await Sync.settle([device])
    let entry = try #require(try await device.registryEntry())
    let name = try PodcastCloudIdentity.recordName(
      kind: "state",
      components: [
        entry.subscriptionUUID, entry.generationUUID, PodcastCloudIdentity.episodeDigest(identityKey: "guid:ep1"),
      ], key: key)
    let applier = PodcastCloudProjectingApplier(recordNameKeys: device.keys)
    let projected = try await device.database.writeAsync { db in
      let payload = try #require(try PodcastCloudRegistryStore.acceptedPayload(in: db, recordName: name))
      let decoded = try PodcastCloudRecordCodec.decodeEpisodeState(PodcastCloudRecordPayload.decode(payload))
      let collision = try PodcastCloudEpisodeState(
        position: 50, isFinished: false, isDismissed: false, writeStamp: decoded.state.writeStamp)
      return try applier.applyResolvedEpisodeState(
        .init(recordName: "foreign", episodeId: episode, state: collision, identity: decoded.identity), in: db)
    }
    #expect(!projected)
    #expect(try await device.state(episode)?.position == 500)
  }

  /// H: both devices play the same episode while an explicit action (a reset) arrives. Counts
  /// the records the fleet sends over ten rounds of exchange.
  @Test func twoDevicesPlayingTheSameEpisodeSettle() async throws {
    let server = FakePodcastCloudServer()
    let playingA = Locked<PodcastCloudPlayback>(.idle)
    let playingB = Locked<PodcastCloudPlayback>(.idle)
    let a = try await Device.make(key: key, server: server, cloudPlayback: { playingA.value })
    let b = try await Device.make(key: key, server: server, cloudPlayback: { playingB.value })
    try await a.subscribe()
    let aEpisode = try await a.addEpisode()
    try await Sync.settle([a, b])
    let bEpisode = try await b.addEpisode()
    _ = try await RSSEpisodeStateStore(database: a.database).recordTick(
      episodeId: aEpisode, position: 600, finished: false, capturedSequence: 0, now: a.now)
    try await Sync.settle([a, b])

    playingA.value = .playing(aEpisode)
    playingB.value = .playing(bEpisode)
    server.advance(by: 10)
    _ = try await RSSEpisodeStateStore(database: a.database).resetProgress(episodeId: aEpisode, now: a.now)

    var perRound: [Int] = []
    for _ in 0..<10 {
      let before = server.saveCount
      server.advance(by: 5)
      for device in [a, b] { try await device.sync() }
      perRound.append(server.saveCount - before)
    }
    let late = perRound.dropFirst(3).reduce(0, +)
    #expect(late <= 3, "republishes per round after both stop ticking: \(perRound)")
    #expect(try await a.state(aEpisode)?.position == 600)
    #expect(try await b.state(bEpisode)?.position == 600)
    try await Sync.expectQuiet([a, b], server: server)
  }
}
