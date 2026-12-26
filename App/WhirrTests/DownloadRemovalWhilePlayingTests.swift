import AppModel
import Foundation
import GRDB
import Persistence
import SyncEngine
import TestSupport
import Testing

@testable import Whirr

/// A download removed by hand, or with an episode archived by hand, closes the title playing from
/// it, whichever graph composed the download intents.
@MainActor
@Suite("Removing a download while it plays", .serialized)
struct DownloadRemovalWhilePlayingTests {
  enum Graph: CaseIterable, Sendable { case signedIn, signedOut, podcastsOnly }

  @Test(arguments: Graph.allCases)
  func handRemovalClosesTheLoadedTitle(graph: Graph) async throws {
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let environment = try Self.environment(graph)
    let playback = PlaybackModelHarness()
    try #require(environment.runtimePlayback).model = playback.model
    await playback.startStreaming(PlaybackFixture.prepared(itemID: "book", source: .local))
    try #require(playback.model.loadedItemID == "book")

    try await environment.dependencies.downloadIntents.purgeItemDownload(
      itemID: "book", source: .itemDetail)

    #expect(playback.model.loadedItemID == nil)
    #expect(playback.sync.calls.contains(.stopSession))
  }

  /// The close is complete, with the place saved, before the archived episode's file is touched.
  @Test(arguments: Graph.allCases)
  func archivingClosesTheEpisodePlayingFromItsDownload(graph: Graph) async throws {
    let database = try AppDatabase.inMemory()
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let environment = try Self.environment(graph, database: database)
    let episodes = try await Self.downloadedEpisodes(in: database)
    let playback = try await Self.playing(episodes[0], .local, in: environment)
    playback.player.state.globalPosition = 42
    playback.sync.holdStopSession()

    let archive = environment.makeEpisodeArchive()
    let archiving = Task { await archive.set([episodes[0]], archived: true) }
    await waitUntil { playback.sync.calls.contains(.stopSession) }
    #expect(try await Self.downloads(in: database) == ["one", "two"])
    playback.sync.releaseStopSession()
    #expect(await archiving.value)
    #expect(archive.notice?.message == "1 episode archived", "the download went too")

    #expect(playback.model.loadedItemID == nil)
    #expect(try await Self.downloads(in: database) == ["two"])
    let savedItsPlace = playback.sync.calls.contains {
      if case .recordProgressTick(episodes[0].itemID, 42, _, false, _) = $0 { true } else { false }
    }
    #expect(savedItsPlace)
  }

  /// A stream plays on when its own download goes, and a local episode when another's does.
  @Test(arguments: [(PreparedPlaybackSource.streaming, "one"), (.local, "two")])
  func archivingLeavesAStreamAndAnotherEpisodePlaying(source: PreparedPlaybackSource, archived: String) async throws {
    let database = try AppDatabase.inMemory()
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let environment = try Self.environment(.signedIn, database: database)
    let episodes = try await Self.downloadedEpisodes(in: database)
    let playback = try await Self.playing(episodes[0], source, in: environment)
    let archive = environment.makeEpisodeArchive()

    #expect(await archive.set(Set(episodes.filter { $0.episodeID == archived }), archived: true))

    #expect(archive.notice?.message == "1 episode archived", "the download went too")
    #expect(playback.model.loadedEpisodeID == "one")
    #expect(playback.sync.calls.contains(.stopSession) == false)
    #expect(try await Self.downloads(in: database) == [archived == "one" ? "two" : "one"])
  }

  private static func playing(
    _ episode: ListeningIdentity, _ source: PreparedPlaybackSource, in environment: AppEnvironment
  ) async throws -> PlaybackModelHarness {
    let playback = PlaybackModelHarness()
    try #require(environment.runtimePlayback).model = playback.model
    await playback.startStreaming(
      PlaybackFixture.prepared(itemID: episode.itemID, episodeID: episode.episodeID, source: source))
    try #require(playback.model.loadedEpisodeID == episode.episodeID)
    return playback
  }

  /// Two downloaded episodes of a followed RSS show.
  private static func downloadedEpisodes(in database: AppDatabase) async throws -> [ListeningIdentity] {
    let feed = try await RSSFeedStore(database: database).subscribe(
      feedURL: URL(string: "https://removal-while-playing.invalid/feed")!, title: "Show", author: nil,
      synopsis: nil, artworkURL: nil, subscribedAt: Date())
    try await database.writeAsync { db in
      for key in ["one", "two"] {
        var episode = RSSEpisodeRecord(
          feedId: feed, identityKey: key, title: key,
          enclosureURL: "https://removal-while-playing.invalid/\(key).mp3", lastSeenGeneration: 0)
        try episode.insert(db)
        var download = RSSDownloadRecord(
          episodeId: try #require(episode.id), state: .completed,
          relativePath: "\(RSSFileRoot.directoryName)/\(key).mp3",
          decidedStamp: Date(), createdAt: Date(), updatedAt: Date())
        try download.insert(db)
      }
    }
    return try ["one", "two"].map { try #require(ListeningIdentity.rssEpisode(feedID: feed, episodeID: $0)) }
  }

  private static func downloads(in database: AppDatabase) async throws -> [String] {
    try await database.readAsync {
      try String.fetchAll(
        $0,
        sql: """
          SELECT episode.identityKey FROM rssDownload AS download
          JOIN rssEpisode AS episode ON episode.id = download.episodeId ORDER BY episode.id
          """)
    }
  }

  private static func environment(_ graph: Graph, database: AppDatabase? = nil) throws -> AppEnvironment {
    // Services are kept per account for the process, so without this they would read the last test's database.
    PodcastBackgroundRefreshHardware.cachedServices = nil
    let database = try database ?? AppDatabase.inMemory()
    if graph == .signedIn {
      _ = try AccountDAO(database: database).save(
        AccountRecord(
          clientUUID: "removal-while-playing",
          serverBaseURL: "https://removal-while-playing.invalid",
          serverUserId: "removal-while-playing-user", serverVersion: "2.35.1"))
    }
    let accountState =
      graph == .podcastsOnly
      ? AccountLaunchState(account: nil, removalIsPending: false, podcastsOnlyModeEnabled: true)
      : nil
    return AppEnvironment(
      hardware: PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering()),
      mode: graph == .podcastsOnly ? .automatic : .runtime,
      database: database,
      accountState: accountState,
      applicationSupportDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(
        "whirr-removal-\(UUID().uuidString)", isDirectory: true),
      defaults: .standard)
  }
}
