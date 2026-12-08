import Foundation
import Persistence
import TestSupport
import Testing

@testable import SyncEngine

@Suite("Download request source")
struct DownloadRequestSourceTests {
  @Test(
    "each automatic requester stamps its own source on the row it creates",
    arguments: [
      DownloadRequestSource.upNext, .savedForLater, .pinnedList, .smartList, .nextInSeries,
    ])
  func eachRequesterStampsItsSource(source: DownloadRequestSource) async throws {
    let harness = try await DownloadCoordinatorHarness()
    _ = try await harness.seedStoredEpisode("episode-a")

    try await harness.coordinator.requests(from: source).requestEpisodeDownload(
      itemID: DownloadCoordinatorHarness.podcastItemID, episodeID: "episode-a")

    let row = try #require(harness.fetchDownloads(itemId: harness.podcastItemRowId).first)
    #expect(row.requestSource == source)
    #expect(row.origin == .manual, "the source labels the row; it does not change who may reap it")
  }

  @Test("a tap in the app records no source")
  func aTapRecordsNoSource() async throws {
    let harness = try await DownloadCoordinatorHarness()
    _ = try await harness.seedStoredEpisode("episode-a")

    try await harness.coordinator.requestEpisodeDownload(
      itemID: DownloadCoordinatorHarness.podcastItemID, episodeID: "episode-a")

    let row = try #require(harness.fetchDownloads(itemId: harness.podcastItemRowId).first)
    #expect(row.requestSource == nil)
  }

  @Test("a later request keeps the source of the one that created the row")
  func aLaterRequestKeepsTheFirstSource() async throws {
    let harness = try await DownloadCoordinatorHarness()
    _ = try await harness.seedStoredEpisode("episode-a")

    try await harness.coordinator.requests(from: .smartList).requestEpisodeDownload(
      itemID: DownloadCoordinatorHarness.podcastItemID, episodeID: "episode-a")
    try await harness.coordinator.requests(from: .upNext).requestEpisodeDownload(
      itemID: DownloadCoordinatorHarness.podcastItemID, episodeID: "episode-a")
    try await harness.coordinator.requestEpisodeDownload(
      itemID: DownloadCoordinatorHarness.podcastItemID, episodeID: "episode-a")

    let rows = try harness.fetchDownloads(itemId: harness.podcastItemRowId)
    #expect(rows.count == 1)
    #expect(rows.first?.requestSource == .smartList)
  }

  @Test("a native episode is stamped through the same requester")
  func aNativeEpisodeIsStamped() async throws {
    let harness = try await DownloadCoordinatorHarness()
    let feedID = try await RSSFeedStore(database: harness.database).subscribe(
      feedURL: URL(string: "https://feeds.example.test/source")!, title: "Feed", author: nil,
      synopsis: nil, artworkURL: nil, subscribedAt: Date())
    _ = try await RSSEpisodeStore(database: harness.database).applyRefresh(
      feedId: feedID,
      episodes: [
        RSSEpisodeUpsert(
          identityKey: "native", title: "Native",
          enclosureURL: URL(string: "https://media.example.test/native.mp3")!,
          enclosureType: "audio/mpeg", declaredBytes: 50)
      ])
    let itemID = try #require(PodcastSourceIdentity.rss(feedId: feedID)?.itemId)

    try await harness.coordinator.requests(from: .upNext).requestEpisodeDownload(
      itemID: itemID, episodeID: "native")

    let episode = try #require(
      await RSSEpisodeStore(database: harness.database).fetchEpisode(
        feedId: feedID, identityKey: "native"))
    let episodeRowID = try #require(episode.id)
    let row = try #require(try await harness.rssDownloadStore.fetchAsync(episodeId: episodeRowID))
    #expect(row.requestSource == .upNext)
  }
}

extension DownloadCoordinatorHarness {
  fileprivate func seedStoredEpisode(_ episodeID: String) async throws -> PodcastEpisodeRecord {
    try await seedPodcastEpisode(
      episodeID: episodeID, storedAudioIno: "ino-\(episodeID)", expectedSize: 4_096,
      mimeType: "audio/mpeg", duration: 180)
  }
}
