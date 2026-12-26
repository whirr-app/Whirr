import CryptoKit
import Foundation
import GRDB
import Persistence
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

/// Whole restores through the real exporter, file, service, stores and, where sync is on, the real
/// sync runtime.
@MainActor
@Suite(.timeLimit(.minutes(2))) struct PodcastBackupRestoreJourneyTests {
  typealias Runtime = PodcastCloudSyncRuntimeTests

  // MARK: - Once, or stopped and tried again

  private typealias Store = BackupJourneyStore

  /// The destination keeps its later place, its setting and the larger figure for each shared day,
  /// and gains the save, the bookmark, the list and the day only the file has.
  private static let merged = Store.Holdings(
    shows: [Store.feedURL.absoluteString], keepLatest: [3], keepLatestEverywhere: 7, places: ["guid:heard": 900],
    saved: ["guid:saved"], bookmark: "guid:heard",
    lists: [.init(name: "Commute", hidden: ["guid:hidden1", "guid:hidden2"])],
    listening: ["\(Store.raisedDay) 400", "\(Store.fileOnlyDay) 300", "\(Store.sharedDay) 900"])

  private static func restoreModel(_ store: Store) -> PodcastBackupRestoreModel {
    PodcastBackupRestoreModel(service: store.service(), sync: nil, refreshFeeds: { _ in })
  }

  private static func restore(_ file: Data, onto store: Store) async -> PodcastBackupRestoreModel {
    let model = restoreModel(store)
    await model.read(file)
    await model.confirm()
    if case .finished = model.phase {} else { Issue.record("expected finished, got \(model.phase)") }
    return model
  }

  @Test func aRestoreMergesAndDoingItAgainChangesNothing() async throws {
    let file = try await Store.source().exportFile()
    let target = try await Store.destination()
    _ = await Self.restore(file, onto: target)
    #expect(try await target.holdings() == Self.merged)
    _ = await Self.restore(file, onto: target)
    #expect(try await target.holdings() == Self.merged)
  }

  enum Stop: CaseIterable { case afterContents, inTheList, afterLists, afterHistory }

  /// The app dies part-way. The sections it committed stay readable, and the same file, chosen
  /// again after a relaunch, ends where a single restore does.
  ///
  /// The committed prefix runs through the service itself, so nothing is left running to write
  /// after the store reopens; the model's own suspension points are not what is stopped here.
  @Test(arguments: Stop.allCases)
  func aRestoreStoppedPartWayEndsTheSameOnRetry(stop: Stop) async throws {
    let file = try await Store.source().exportFile()
    let target = try await Store.destination()
    let service = target.service()
    let document = try await service.read(file)
    _ = try await service.restore(document)
    var expected = Self.merged
    expected.lists = []
    expected.listening = ["\(Store.raisedDay) 100", "\(Store.sharedDay) 900"]
    switch stop {
    case .afterContents: break
    case .inTheList:
      try await Self.failSecondHiddenEpisode(in: target.database)
      await #expect(throws: DatabaseError.self) { try await service.restoreSmartLists(document) }
    case .afterLists:
      _ = try await service.restoreSmartLists(document)
      expected.lists = Self.merged.lists
    case .afterHistory:
      _ = try await service.restoreSmartLists(document)
      _ = try await service.restoreListeningHistory(document)
      expected = Self.merged
    }

    try target.reopen()
    #expect(try await target.holdings() == expected, "what the stopped restore left")
    if stop == .inTheList {
      try await target.database.writeAsync { db in try db.execute(sql: "DROP TRIGGER stopAtSecond") }
    }
    let model = await Self.restore(file, onto: target)
    #expect(model.smartListsFailed == false && model.listeningFailed == false)
    #expect(try await target.holdings() == Self.merged)
  }

  nonisolated private static func failSecondHiddenEpisode(in database: AppDatabase) async throws {
    try await database.writeAsync { db in
      try db.execute(
        sql: """
          CREATE TRIGGER stopAtSecond BEFORE INSERT ON smartListHiddenEpisode
          WHEN (SELECT COUNT(*) FROM smartListHiddenEpisode) = 1
          BEGIN SELECT RAISE(ABORT, 'stopped'); END
          """)
    }
  }

  /// With the app still running, a list that cannot be saved is reported, the listening after it is
  /// still restored, and choosing the file again adds the whole list.
  @Test func aFailedListIsReportedAndDoesNotStopTheListening() async throws {
    let file = try await Store.source().exportFile()
    let target = try await Store.destination()
    try await Self.failSecondHiddenEpisode(in: target.database)
    let model = await Self.restore(file, onto: target)
    #expect(model.smartListsFailed && model.smartListOutcome == nil)
    #expect(model.listeningFailed == false && model.listeningOutcome?.daysAdded == 1)
    var expected = Self.merged
    expected.lists = []
    #expect(try await target.holdings() == expected)

    try await target.database.writeAsync { db in try db.execute(sql: "DROP TRIGGER stopAtSecond") }
    await model.read(file)
    #expect(model.smartListsPending == 1, "the retry is offered")
    await model.confirm()
    #expect(model.smartListsFailed == false)
    #expect(try await target.holdings() == Self.merged)
  }

  // MARK: - A clean device, and files that are refused

  @Test func aCleanDeviceGetsEverythingInTheFile() async throws {
    let source = try await Store.source()
    let target = try Store()
    _ = await Self.restore(try await source.exportFile(), onto: target)
    #expect(
      try await target.holdings()
        == Store.Holdings(
          shows: [Store.feedURL.absoluteString], keepLatest: [5], keepLatestEverywhere: 7, places: ["guid:heard": 240],
          saved: ["guid:saved"], bookmark: "guid:heard",
          lists: [.init(name: "Commute", hidden: ["guid:hidden1", "guid:hidden2"])],
          listening: ["\(Store.raisedDay) 400", "\(Store.fileOnlyDay) 300", "\(Store.sharedDay) 600"]))
  }

  /// Names match without regard to case, so one of two such lists is kept.
  @Test func twoListsWhoseNamesDifferOnlyInCaseBecomeOne() async throws {
    let source = try Store()
    try await source.follow(at: Store.start)
    try await source.createList("Gym")
    try await source.createList("gym", hiding: ["hidden1"])
    let target = try Store()
    let model = await Self.restore(try await source.exportFile(), onto: target)
    #expect(try await target.holdings().lists == [.init(name: "Gym")])
    #expect(model.smartListOutcome?.listsAdded == 1 && model.smartListOutcome?.listsSkippedExisting == 1)
  }

  /// Looking writes nothing, however often, and says what confirming then does.
  @Test func aPreviewWritesNothingAndMatchesTheRestore() async throws {
    let file = try await Store.source().exportFile()
    let target = try await Store.destination()
    let before = try await target.holdings()
    let model = Self.restoreModel(target)
    await model.read(file)
    guard case .preview(_, let first) = model.phase else {
      Issue.record("expected a preview, got \(model.phase)")
      return
    }
    model.reset()
    await model.read(file)
    guard case .preview(_, let second) = model.phase else {
      Issue.record("expected a preview, got \(model.phase)")
      return
    }
    #expect(first == second)
    #expect(try await target.holdings() == before)
    let lists = model.smartListsPending
    let days = model.listeningDaysPending
    await model.confirm()
    #expect(model.phase == .finished(first))
    #expect(model.smartListOutcome?.listsAdded == lists && model.listeningOutcome?.calendarDays == days)
  }

  enum Damage: CaseIterable { case cutShort, changedInside, newerVersion }

  @Test(arguments: Damage.allCases)
  func aRefusedFileSaysWhyAndChangesNothing(damage: Damage) async throws {
    let file = try await Store.source().exportFile()
    let text = try #require(String(data: file, encoding: .utf8))
    let refused: Data
    switch damage {
    case .cutShort: refused = file.prefix(file.count / 2)
    case .changedInside:
      #expect(text.contains("Commute"))
      refused = Data(text.replacingOccurrences(of: "Commute", with: "Commuter").utf8)
    case .newerVersion:
      refused = try Self.rewrapped(file) { $0["version"] = 2 }
    }
    let target = try await Store.destination()
    let before = try await target.holdings()
    let model = Self.restoreModel(target)
    await model.read(refused)
    #expect(model.phase == .failed(damage == .newerVersion ? .newerVersion : .unreadable))
    await model.confirm()
    #expect(try await target.holdings() == before)
  }

  /// The file with its payload changed and its checksum made right again.
  private static func rewrapped(_ file: Data, change: (inout [String: Any]) -> Void) throws -> Data {
    var envelope = try #require(JSONSerialization.jsonObject(with: file) as? [String: Any])
    let text = try #require(envelope["payload"] as? String)
    var payload = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    change(&payload)
    let changed = try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys)
    envelope["payload"] = String(data: changed, encoding: .utf8)
    envelope["sha256"] = SHA256.hash(data: changed).map { String(format: "%02x", $0) }.joined()
    return try JSONSerialization.data(withJSONObject: envelope)
  }

  /// The first build's own file, read by this one.
  @Test func aFileFromTheFirstBuildThatWroteThemStillRestores() async throws {
    let target = try Store()
    let model = await Self.restore(FirstBackupFile.data, onto: target)
    #expect(
      try await target.holdings()
        == Store.Holdings(
          shows: ["https://example.com/other.xml", Store.feedURL.absoluteString], keepLatest: [nil, 5],
          places: ["guid:heard": 240, "guid:finished": 0], saved: ["guid:saved"], bookmark: "guid:heard"))
    let contents = try await NativePodcastBackupReader(database: target.database).contents()
    #expect(contents.showOrderMode == "custom" && contents.feeds.map(\.customSortIndex) == [0, 1])
    let finished = try #require(contents.episodes.first { $0.identityKey == "guid:finished" }?.state)
    #expect(finished.finished && finished.updatedAt == Date(timeIntervalSince1970: 1_790_000_200))
    #expect(model.smartListOutcome == nil && model.listeningOutcome == nil)
    #expect(model.smartListsFailed == false && model.listeningFailed == false)
  }

  // MARK: - With iCloud Sync on

  /// A file holding one followed show.
  private static func oneShowFile(at date: Date) async throws -> Data {
    let source = try AppDatabase.inMemory()
    _ = try await RSSFeedStore(database: source).subscribe(
      feedURL: Runtime.feedURL, title: "Show", author: nil, synopsis: nil, artworkURL: nil, subscribedAt: date)
    return try await NativePodcastBackupExporter(database: source).exportBackup(at: date).data
  }

  static func model(for device: Runtime.Device) -> PodcastBackupRestoreModel {
    PodcastBackupRestoreModel(
      service: NativePodcastBackupRestoreService(database: device.database), sync: device.runtime,
      refreshFeeds: { _ in })
  }

  static func syncIsUp(on device: Runtime.Device) async {
    _ = await awaitCondition("sync is up to date") { await device.runtime.status() == .upToDate }
  }

  private static func syncingDevice(_ server: FakePodcastCloudServer) async throws -> Runtime.Device {
    let device = try Runtime.Device(server: server, keyring: SharedPodcastCloudKeyring())
    #expect(device.consent.grant())
    await syncIsUp(on: device)
    server.advance(by: 60)
    return device
  }

  /// Being offline leaves the status at up to date, and a failed zone fetch does not even throw.
  /// Either way other devices' newer listening may not have arrived, so nothing is restored; the
  /// same file goes in once a fetch completes.
  @Test(arguments: [PodcastCloudNetworkSwitch.Reach.offline, .zoneFetchFails])
  func aRestoreWaitsForAFetchThatCompletes(reach: PodcastCloudNetworkSwitch.Reach) async throws {
    let server = FakePodcastCloudServer()
    let device = try await Self.syncingDevice(server)
    defer { device.running.cancel() }
    let file = try await Self.oneShowFile(at: server.now)
    let model = Self.model(for: device)

    device.network.set(reach)
    await model.read(file)
    await model.confirm()
    #expect(model.phase == .failed(.syncNotReady))
    #expect(try await device.feedCount() == 0, "nothing was restored")

    device.network.set(.online)
    server.advance(by: 60)
    model.reset()
    await model.read(file)
    await model.confirm()
    guard case .finished(let outcome) = model.phase else {
      Issue.record("expected finished, got \(model.phase)")
      return
    }
    #expect(outcome.showsAdded == 1)
    #expect(try await device.feedCount() == 1)
  }

  /// What the other devices sent has arrived; this device's own sends can follow later.
  @Test func aFailedSendAfterACompletedFetchDoesNotBlockTheRestore() async throws {
    let server = FakePodcastCloudServer()
    let device = try await Self.syncingDevice(server)
    defer { device.running.cancel() }
    let model = Self.model(for: device)
    device.network.set(.sendsFail)
    await model.read(try await Self.oneShowFile(at: server.now))
    await model.confirm()
    #expect(try await device.feedCount() == 1)
  }

  /// A phone whose clock ran ahead at its last sync has a stored date later than any fetch it can
  /// make now. That fetch still counts.
  @Test func aRestoreAfterTheClockWasSetBackIsNotRefused() async throws {
    let server = FakePodcastCloudServer()
    let lastSync = MemoryLastSync()
    let ahead = server.now.addingTimeInterval(86_400)
    lastSync.save(ahead)
    let device = try Runtime.Device(server: server, keyring: SharedPodcastCloudKeyring(), lastSync: lastSync)
    defer { device.running.cancel() }
    // Offline at launch, so the stored date is still the one the restore starts from.
    device.network.set(.offline)
    #expect(device.consent.grant())
    _ = await awaitCondition("sync has started") {
      let status = await device.runtime.status()
      return status != .off && status != .bootstrapping
    }
    #expect(await device.runtime.lastSuccessfulSync() == ahead)
    device.network.set(.online)
    let model = Self.model(for: device)
    await model.read(try await Self.oneShowFile(at: server.now))
    await model.confirm()
    #expect(try await device.feedCount() == 1)
    #expect(await device.runtime.lastSuccessfulSync() == server.now)
  }

  /// With sync never turned on, no fetch is asked for and nothing reaches iCloud.
  @Test func aRestoreWithSyncOffTouchesNothingInICloud() async throws {
    let server = FakePodcastCloudServer()
    let device = try Runtime.Device(server: server, keyring: SharedPodcastCloudKeyring())
    defer { device.running.cancel() }
    device.network.set(.offline)
    let model = Self.model(for: device)
    await model.read(try await Self.oneShowFile(at: server.now))
    await model.confirm()
    #expect(try await device.feedCount() == 1)
    #expect(server.zoneExists == false && server.saveCount == 0)
  }
}
