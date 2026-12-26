import Foundation
import GRDB
import Persistence
import SyncEngine

@testable import AppModel

/// A temporary on-disk store a test can close and open again, as a killed app's is.
@MainActor final class BackupJourneyStore {
  nonisolated static let start = Date(timeIntervalSince1970: 1_800_000_000)
  nonisolated static let feedURL = URL(string: "https://example.com/show.xml")!
  nonisolated static let sharedDay = "2027-01-14"
  nonisolated static let fileOnlyDay = "2027-01-13"
  /// A day the file has more of than the destination does.
  nonisolated static let raisedDay = "2027-01-12"

  private let directory: URL
  private(set) var database: AppDatabase

  init() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("BackupJourney-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    database = try Self.open(in: directory)
  }

  deinit { try? FileManager.default.removeItem(at: directory) }

  func reopen() throws { database = try Self.open(in: directory) }

  private static func open(in directory: URL) throws -> AppDatabase {
    try AppDatabase.onDisk(
      at: directory.appendingPathComponent("whirr.sqlite"), fileAttributes: POSIXFileAttributeApplier())
  }

  // MARK: - What the person did

  /// Follows the show and refreshes it, so its four episodes are in the catalogue.
  @discardableResult
  func follow(at date: Date) async throws -> Int64 {
    let store = RSSFeedStore(database: database)
    _ = try await store.subscribe(
      feedURL: Self.feedURL, title: "Show", author: "Host", synopsis: nil, artworkURL: nil, subscribedAt: date)
    let feedID = try await feedID()
    _ = try await RSSEpisodeStore(database: database).applyRefresh(
      feedId: feedID,
      episodes: ["heard", "saved", "hidden1", "hidden2"].map { (name: String) in
        RSSEpisodeUpsert(
          identityKey: "guid:\(name)", guid: name, title: name,
          enclosureURL: URL(string: "https://example.com/\(name).mp3")!, enclosureType: "audio/mpeg",
          durationSeconds: 3_600)
      }, notificationContext: .foreground(discoveredAt: date))
    try await store.applyChannelMetadata(
      feedId: feedID, title: "Show", author: "Host", synopsis: nil, language: nil, artworkURL: nil,
      showType: nil, websiteURL: nil, refreshedAt: date)
    return feedID
  }

  func feedID() async throws -> Int64 {
    let feed = try await RSSFeedStore(database: database).fetchFeeds().first
    guard let id = feed?.id else { throw CocoaError(.coderValueNotFound) }
    return id
  }

  func listen(to second: Double, at date: Date) async throws {
    let feedID = try await feedID()
    let id = try await RSSEpisodeStore(database: database)
      .fetchEpisodeIDs(feedId: feedID, identityKeys: ["guid:heard"])["guid:heard"]
    _ = try await RSSEpisodeStateStore(database: database).recordTick(
      episodeId: id ?? 0, position: second, finished: false, capturedSequence: 0, now: date)
  }

  func credit(_ seconds: Double, on day: String, at date: Date) async throws {
    try await NativeListeningLedgerStore(database: database).merge([
      NativeListeningBackupDay(
        dayKey: day, feedFingerprint: PodcastFeedIdentity.fingerprint(Self.feedURL.absoluteString) ?? "",
        seconds: seconds, lastCreditedAt: date, showTitle: "Show", showAuthor: "Host")
    ])
  }

  func createList(_ name: String, hiding episodes: [String] = []) async throws {
    let itemID = "rss:\(try await feedID())"
    _ = try await SmartListStore(database: database).create(
      name: name, rules: .default,
      shows: [.init(ref: .native(feedURL: Self.feedURL.absoluteString), role: .included, titleSnapshot: "Show")])
    guard let list = try await SmartListStore(database: database).lists().last else { return }
    try await SmartListHiddenEpisodeStore(database: database).hide(
      listID: list.id, episodes: episodes.map { (itemID: itemID, episodeID: "guid:\($0)") })
  }

  /// The device the file comes from: four minutes in, one save, a bookmark, a list hiding two
  /// episodes, and ten minutes on the shared day after five the day before.
  static func source() async throws -> BackupJourneyStore {
    let store = try BackupJourneyStore()
    let feedID = try await store.follow(at: start)
    try await store.listen(to: 240, at: start.addingTimeInterval(100))
    try await NativeSavedShelfStore(database: store.database, now: { start.addingTimeInterval(110) })
      .save(.rssEpisode(itemID: "rss:\(feedID)", episodeID: "guid:saved"))
    try await RSSPlaybackBookmarkStore(database: store.database).setBookmark(
      feedId: feedID, episodeID: "guid:heard", now: start.addingTimeInterval(120))
    try await RSSFeedSettingsStore(database: store.database).setKeepLatestOverride(feedId: feedID, count: 5)
    try await RSSFeedStore(database: store.database).replaceCustomOrder(feedIds: [feedID])
    try await store.database.writeAsync { db in
      var settings = NativePodcastSettingsRecord()
      settings.keepLatestCount = 7
      try settings.save(db)
    }
    try await store.createList("Commute", hiding: ["hidden1", "hidden2"])
    try await store.credit(600, on: sharedDay, at: start.addingTimeInterval(130))
    try await store.credit(300, on: fileOnlyDay, at: start.addingTimeInterval(-86_400))
    try await store.credit(400, on: raisedDay, at: start.addingTimeInterval(-172_800))
    return store
  }

  /// The device it goes to: the same show, its own setting, a later place, and fifteen minutes on
  /// the shared day.
  static func destination() async throws -> BackupJourneyStore {
    let store = try BackupJourneyStore()
    let feedID = try await store.follow(at: start.addingTimeInterval(1_000))
    try await store.listen(to: 900, at: start.addingTimeInterval(2_000))
    try await RSSFeedSettingsStore(database: store.database).setKeepLatestOverride(feedId: feedID, count: 3)
    try await store.credit(900, on: sharedDay, at: start.addingTimeInterval(2_000))
    try await store.credit(100, on: raisedDay, at: start.addingTimeInterval(-172_900))
    return store
  }

  func exportFile() async throws -> Data {
    try await NativePodcastBackupExporter(database: database)
      .exportBackup(at: Self.start.addingTimeInterval(500)).data
  }

  func service() -> NativePodcastBackupRestoreService {
    NativePodcastBackupRestoreService(database: database, now: { Self.start.addingTimeInterval(3_000) })
  }

  // MARK: - What the device holds

  /// The facts a restore is judged by, read back through the stores and named without row ids.
  struct Holdings: Equatable {
    var shows: [String] = []
    var keepLatest: [Int?] = []
    var keepLatestEverywhere = 3
    var showOrder = "custom"
    /// Place by episode, for those with one.
    var places: [String: Double] = [:]
    var saved: Set<String> = []
    var bookmark: String?
    /// One entry per list, in order, so a list added twice shows.
    var lists: [List] = []
    /// One entry per show-day, likewise.
    var listening: [String] = []

    struct List: Equatable {
      var name: String
      var shows = [BackupJourneyStore.feedURL.absoluteString]
      var hidden: Set<String> = []
    }
  }

  func holdings() async throws -> Holdings {
    let contents = try await NativePodcastBackupReader(database: database).contents()
    var holdings = Holdings()
    holdings.shows = contents.feeds.map(\.feedURL)
    holdings.keepLatestEverywhere = contents.globalSettings.keepLatestCount
    holdings.showOrder = contents.showOrderMode
    holdings.keepLatest = contents.feeds.map { $0.settings?.keepLatest }
    for episode in contents.episodes {
      if let state = episode.state { holdings.places[episode.identityKey] = state.position }
      if episode.savedAt != nil { holdings.saved.insert(episode.identityKey) }
    }
    holdings.bookmark = contents.bookmark?.identityKey
    let lists = SmartListStore(database: database)
    for list in try await lists.lists() {
      let hidden = try await SmartListHiddenEpisodeStore(database: database).hiddenEpisodes(listID: list.id)
      holdings.lists.append(
        .init(
          name: list.name, shows: try await lists.shows(listID: list.id).map(\.showKey),
          hidden: Set(hidden.map(\.episodeID))))
    }
    holdings.listening = try await NativeListeningLedgerStore(database: database).backupDays()
      .map { "\($0.dayKey) \(Int($0.seconds))" }
    return holdings
  }
}

/// A backup file as the first build that could export one wrote it, before learned ads, Smart Lists
/// and listening history were added.
///
/// Written on 25 December 2026 by the exporter at `ad722d481` (25 September 2026), run over an
/// invented library: two followed shows in a hand-made order, one with a setting of its own, a
/// place, a finish, a save and a bookmark. It is a frozen input. Never write it again with a later
/// build: a change it cannot survive is the thing it is here to show.
enum FirstBackupFile {
  static let data = Data(text.utf8)

  private static let text = #"""
    {"payload":"{\"episodeIdentities\":[{\"aliases\":[\"guid:saved\"],\"digest\":\"14f6740a3a37e1251aa99\#
    287074aa4e8c9e0acbe487c9a980c1ff2978efdb778\",\"enclosureURL\":\"https:\\\/\\\/example.com\\\/saved.\#
    mp3\",\"generationUUID\":\"F69EB03D-EA86-8084-95FC-B69A62B2268B\",\"guid\":\"saved\",\"representativ\#
    eDigest\":\"14f6740a3a37e1251aa99287074aa4e8c9e0acbe487c9a980c1ff2978efdb778\",\"subscriptionUUID\":\#
    \"B3B1EC43-630C-82AB-A565-4051EF883BE3\"},{\"aliases\":[\"guid:finished\"],\"digest\":\"573cc5458a12\#
    ae6e71b61d875e00f6ebcbbd9fd6ff0d554858d45ec5f149c5d1\",\"enclosureURL\":\"https:\\\/\\\/example.com\#
    \\\/finished.mp3\",\"generationUUID\":\"F69EB03D-EA86-8084-95FC-B69A62B2268B\",\"guid\":\"finished\"\#
    ,\"representativeDigest\":\"573cc5458a12ae6e71b61d875e00f6ebcbbd9fd6ff0d554858d45ec5f149c5d1\",\"sub\#
    scriptionUUID\":\"B3B1EC43-630C-82AB-A565-4051EF883BE3\"},{\"aliases\":[\"guid:heard\"],\"digest\":\#
    \"64a09a9febed9fb478c34538a57a91b9f1fca6bd9b63aaa0c426757ab70e914d\",\"enclosureURL\":\"https:\\\/\#
    \\\/example.com\\\/heard.mp3\",\"generationUUID\":\"F69EB03D-EA86-8084-95FC-B69A62B2268B\",\"guid\":\#
    \"heard\",\"representativeDigest\":\"64a09a9febed9fb478c34538a57a91b9f1fca6bd9b63aaa0c426757ab70e914\#
    d\",\"subscriptionUUID\":\"B3B1EC43-630C-82AB-A565-4051EF883BE3\"}],\"episodes\":[{\"duration\":3600\#
    ,\"enclosureURL\":\"https:\\\/\\\/example.com\\\/saved.mp3\",\"generationUUID\":\"F69EB03D-EA86-8084\#
    -95FC-B69A62B2268B\",\"guid\":\"saved\",\"identityKey\":\"guid:saved\",\"representativeDigest\":\"14\#
    f6740a3a37e1251aa99287074aa4e8c9e0acbe487c9a980c1ff2978efdb778\",\"resolution\":\"resolved\",\"saved\#
    \":{\"isSaved\":true,\"savedAt\":811693100,\"stamp\":{\"installationUUID\":\"00000000-0000-0000-0000\#
    -000000000000\",\"logicalCounter\":0,\"mutationUUID\":\"19EDD2C1-962C-832B-AFC4-376B98AA5360\",\"phy\#
    sicalMilliseconds\":1790000300000}},\"subscriptionUUID\":\"B3B1EC43-630C-82AB-A565-4051EF883BE3\",\"\#
    title\":\"saved\"},{\"duration\":3600,\"enclosureURL\":\"https:\\\/\\\/example.com\\\/finished.mp3\"\#
    ,\"generationUUID\":\"F69EB03D-EA86-8084-95FC-B69A62B2268B\",\"guid\":\"finished\",\"identityKey\":\#
    \"guid:finished\",\"representativeDigest\":\"573cc5458a12ae6e71b61d875e00f6ebcbbd9fd6ff0d554858d45ec\#
    5f149c5d1\",\"resolution\":\"resolved\",\"state\":{\"state\":{\"explicitEpoch\":{\"installationUUID\#
    \":\"00000000-0000-0000-0000-000000000000\",\"logicalCounter\":0,\"mutationUUID\":\"E78D2185-E57C-8C\#
    B9-BFE1-A61B8510D4E3\",\"physicalMilliseconds\":1790000200000},\"isDismissed\":false,\"isFinished\":\#
    true,\"position\":0,\"writeStamp\":{\"installationUUID\":\"00000000-0000-0000-0000-000000000000\",\"\#
    logicalCounter\":0,\"mutationUUID\":\"E78D2185-E57C-8CB9-BFE1-A61B8510D4E3\",\"physicalMilliseconds\#
    \":1790000200000}},\"updatedAt\":811693000},\"subscriptionUUID\":\"B3B1EC43-630C-82AB-A565-4051EF883\#
    BE3\",\"title\":\"finished\"},{\"duration\":3600,\"enclosureURL\":\"https:\\\/\\\/example.com\\\/hea\#
    rd.mp3\",\"generationUUID\":\"F69EB03D-EA86-8084-95FC-B69A62B2268B\",\"guid\":\"heard\",\"identityKe\#
    y\":\"guid:heard\",\"representativeDigest\":\"64a09a9febed9fb478c34538a57a91b9f1fca6bd9b63aaa0c42675\#
    7ab70e914d\",\"resolution\":\"resolved\",\"state\":{\"state\":{\"explicitEpoch\":{\"installationUUID\#
    \":\"00000000-0000-0000-0000-000000000000\",\"logicalCounter\":0,\"mutationUUID\":\"00000000-0000-00\#
    00-0000-000000000000\",\"physicalMilliseconds\":0},\"isDismissed\":false,\"isFinished\":false,\"posi\#
    tion\":240,\"writeStamp\":{\"installationUUID\":\"00000000-0000-0000-0000-000000000000\",\"logicalCo\#
    unter\":0,\"mutationUUID\":\"F83079D2-0025-890C-8A71-2B7C827FB5CC\",\"physicalMilliseconds\":1790000\#
    100000}},\"updatedAt\":811692900},\"subscriptionUUID\":\"B3B1EC43-630C-82AB-A565-4051EF883BE3\",\"ti\#
    tle\":\"heard\"}],\"exportedAt\":811693300,\"format\":\"com.remoteconcern.whirr.podcasts\",\"globalS\#
    ettings\":{\"allowCellularAutoDownload\":false,\"autoDownloadEnabled\":false,\"deleteAfterPlayed\":f\#
    alse,\"keepLatestCount\":3,\"showOrderMode\":\"custom\",\"writeStamp\":{\"installationUUID\":\"00000\#
    000-0000-0000-0000-000000000000\",\"logicalCounter\":0,\"mutationUUID\":\"4E1A6061-D752-8602-8B41-95\#
    1CDACF7CF9\",\"physicalMilliseconds\":0}},\"lastPlayed\":{\"reference\":{\"generationUUID\":\"F69EB0\#
    3D-EA86-8084-95FC-B69A62B2268B\",\"representativeDigest\":\"64a09a9febed9fb478c34538a57a91b9f1fca6bd\#
    9b63aaa0c426757ab70e914d\",\"subscriptionUUID\":\"B3B1EC43-630C-82AB-A565-4051EF883BE3\"},\"writeSta\#
    mp\":{\"installationUUID\":\"00000000-0000-0000-0000-000000000000\",\"logicalCounter\":0,\"mutationU\#
    UID\":\"2BA0C081-7E9F-89C5-9C67-D8E584843858\",\"physicalMilliseconds\":1790000400000}},\"subscripti\#
    ons\":[{\"author\":\"Host\",\"canonicalizationVersion\":1,\"customOrder\":{\"stamp\":{\"installation\#
    UUID\":\"00000000-0000-0000-0000-000000000000\",\"logicalCounter\":0,\"mutationUUID\":\"0202DFA6-F27\#
    6-85B1-BF90-61E220D8C124\",\"physicalMilliseconds\":1790000000000},\"value\":0},\"lifecycle\":{\"gen\#
    erationUUID\":\"432177BC-3351-815C-9519-5015C21919D2\",\"isFollowed\":true,\"stamp\":{\"installation\#
    UUID\":\"00000000-0000-0000-0000-000000000000\",\"logicalCounter\":0,\"mutationUUID\":\"1D9C08D2-2E9\#
    8-8DA3-974C-43106E6330DE\",\"physicalMilliseconds\":1790000000000},\"subscriptionUUID\":\"4FA8C645-A\#
    34D-8E83-A6AE-FBC37F996F3D\"},\"normalizedURL\":\"https:\\\/\\\/example.com\\\/other.xml\",\"subscri\#
    bedAt\":811692800,\"subscriptionUUID\":\"4FA8C645-A34D-8E83-A6AE-FBC37F996F3D\",\"title\":\"Other\"}\#
    ,{\"author\":\"Host\",\"canonicalizationVersion\":1,\"customOrder\":{\"stamp\":{\"installationUUID\"\#
    :\"00000000-0000-0000-0000-000000000000\",\"logicalCounter\":0,\"mutationUUID\":\"45CF07F8-358C-81AD\#
    -B571-759F33CABA96\",\"physicalMilliseconds\":1790000000000},\"value\":1},\"feedSettings\":{\"autoDo\#
    wnload\":\"inherit\",\"includeInLatest\":true,\"keepLatest\":5,\"notificationOverride\":\"inherit\",\#
    \"stamp\":{\"installationUUID\":\"00000000-0000-0000-0000-000000000000\",\"logicalCounter\":0,\"muta\#
    tionUUID\":\"FE5AC98B-E1D1-84F1-AFCF-5F45AED805CD\",\"physicalMilliseconds\":1790000000000}},\"lifec\#
    ycle\":{\"generationUUID\":\"F69EB03D-EA86-8084-95FC-B69A62B2268B\",\"isFollowed\":true,\"stamp\":{\#
    \"installationUUID\":\"00000000-0000-0000-0000-000000000000\",\"logicalCounter\":0,\"mutationUUID\":\#
    \"5D3C375A-3175-82FD-B06B-3A83BCF26600\",\"physicalMilliseconds\":1790000000000},\"subscriptionUUID\#
    \":\"B3B1EC43-630C-82AB-A565-4051EF883BE3\"},\"normalizedURL\":\"https:\\\/\\\/example.com\\\/show.x\#
    ml\",\"subscribedAt\":811692800,\"subscriptionUUID\":\"B3B1EC43-630C-82AB-A565-4051EF883BE3\",\"titl\#
    e\":\"Show\"}],\"version\":1}","sha256":"ea6383cbba87d834caf5a698fccbb3f2921077fb4d207315620a261c010\#
    8a135"}
    """#
}
