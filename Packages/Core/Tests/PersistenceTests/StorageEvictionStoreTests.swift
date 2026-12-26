import Foundation
import GRDB
import Testing

@testable import Persistence

@Suite struct StorageEvictionStoreTests {

  @Test func bookCandidatesOrderFinishedPlayedThenUnfinishedPlayedThenNeverPlayed() async throws {
    let database = try AppDatabase.inMemory()
    let fixture = try await Fixture(database: database)

    let finished = try await fixture.insertItem(serverItemID: "finished")
    let unfinished = try await fixture.insertItem(serverItemID: "unfinished")
    let neverPlayed = try await fixture.insertItem(serverItemID: "never")
    try fixture.insertCompletedDownload(itemID: finished, bytes: 100)
    try fixture.insertCompletedDownload(itemID: unfinished, bytes: 100)
    try fixture.insertCompletedDownload(itemID: neverPlayed, bytes: 100)
    try await fixture.insertProgress(
      itemID: finished, isFinished: true, lastActivityAt: Date(timeIntervalSince1970: 300))
    try await fixture.insertProgress(
      itemID: unfinished, isFinished: false, lastActivityAt: Date(timeIntervalSince1970: 100))

    let candidates = try await fixture.store.fetchCandidates()

    #expect(candidates.map(\.itemId) == [finished, unfinished, neverPlayed])
    #expect(candidates.last?.lastActivityAt == nil)
  }

  @Test func episodeCandidatesUseEpisodeProgressAndPutNeverPlayedLast() async throws {
    let database = try AppDatabase.inMemory()
    let fixture = try await Fixture(database: database)
    let showID = try await fixture.insertItem(serverItemID: "show", mediaKind: "podcast")
    let first = try await fixture.insertEpisode(itemID: showID, serverEpisodeID: "first")
    let second = try await fixture.insertEpisode(itemID: showID, serverEpisodeID: "second")
    let neverPlayed = try await fixture.insertEpisode(itemID: showID, serverEpisodeID: "never")
    try fixture.insertCompletedDownload(itemID: showID, episodeID: first, bytes: 100)
    try fixture.insertCompletedDownload(itemID: showID, episodeID: second, bytes: 100)
    try fixture.insertCompletedDownload(itemID: showID, episodeID: neverPlayed, bytes: 100)
    try await fixture.insertProgress(
      itemID: showID, episodeID: first, isFinished: true,
      lastActivityAt: Date(timeIntervalSince1970: 300))
    try await fixture.insertProgress(
      itemID: showID, episodeID: second, isFinished: false,
      lastActivityAt: Date(timeIntervalSince1970: 100))

    let candidates = try await fixture.store.fetchCandidates()

    #expect(candidates.map(\.podcastEpisodeId) == [first, second, neverPlayed])
    #expect(candidates.last?.lastActivityAt == nil)
  }

  @Test func inFlightBookIdentityIsExcluded() async throws {
    let database = try AppDatabase.inMemory()
    let fixture = try await Fixture(database: database)
    let itemID = try await fixture.insertItem(serverItemID: "book")
    try fixture.insertCompletedDownload(itemID: itemID, bytes: 100)
    try fixture.insertInFlightDownload(itemID: itemID, holdReason: .waitingForWiFi)

    #expect(try await fixture.store.fetchCandidates().isEmpty)
  }

  @Test func inFlightEpisodeIdentityIsExcluded() async throws {
    let database = try AppDatabase.inMemory()
    let fixture = try await Fixture(database: database)
    let showID = try await fixture.insertItem(serverItemID: "show", mediaKind: "podcast")
    let episodeID = try await fixture.insertEpisode(itemID: showID, serverEpisodeID: "episode")
    try fixture.insertCompletedDownload(itemID: showID, episodeID: episodeID, bytes: 100)
    try fixture.insertInFlightDownload(
      itemID: showID, episodeID: episodeID, holdReason: .waitingForWiFi)

    #expect(try await fixture.store.fetchCandidates().isEmpty)
  }

  @Test func currentlyPlayingBookIdentityIsExcluded() async throws {
    let database = try AppDatabase.inMemory()
    let fixture = try await Fixture(database: database)
    let itemID = try await fixture.insertItem(serverItemID: "book")
    try fixture.insertCompletedDownload(itemID: itemID, bytes: 100)
    try await fixture.insertPlaybackSession(itemID: itemID)

    #expect(try await fixture.store.fetchCandidates().isEmpty)
  }

  @Test func currentlyPlayingEpisodeIdentityIsExcluded() async throws {
    let database = try AppDatabase.inMemory()
    let fixture = try await Fixture(database: database)
    let showID = try await fixture.insertItem(serverItemID: "show", mediaKind: "podcast")
    let episodeID = try await fixture.insertEpisode(itemID: showID, serverEpisodeID: "episode")
    try fixture.insertCompletedDownload(itemID: showID, episodeID: episodeID, bytes: 100)
    try await fixture.insertPlaybackSession(itemID: showID, episodeID: episodeID)

    #expect(try await fixture.store.fetchCandidates().isEmpty)
  }

  @Test func queuedBookIdentityIsExcluded() async throws {
    let database = try AppDatabase.inMemory()
    let fixture = try await Fixture(database: database)
    let itemID = try await fixture.insertItem(serverItemID: "book")
    try fixture.insertCompletedDownload(itemID: itemID, bytes: 100)
    try await fixture.insertQueueEntry(itemID: itemID)

    #expect(try await fixture.store.fetchCandidates().isEmpty)
  }

  @Test func queuedEpisodeIdentityIsExcluded() async throws {
    let database = try AppDatabase.inMemory()
    let fixture = try await Fixture(database: database)
    let showID = try await fixture.insertItem(serverItemID: "show", mediaKind: "podcast")
    let episodeID = try await fixture.insertEpisode(itemID: showID, serverEpisodeID: "episode")
    try fixture.insertCompletedDownload(itemID: showID, episodeID: episodeID, bytes: 100)
    try await fixture.insertQueueEntry(itemID: showID, episodeID: episodeID)

    #expect(try await fixture.store.fetchCandidates().isEmpty)
  }

  @Test func episodeInsideKeepLatestWindowIsExcludedButOlderEpisodeRemains() async throws {
    let database = try AppDatabase.inMemory()
    let fixture = try await Fixture(database: database)
    let showID = try await fixture.insertItem(serverItemID: "show", mediaKind: "podcast")
    try await fixture.insertGlobalPodcastSettings(keepLatestCount: 1)
    let newest = try await fixture.insertEpisode(
      itemID: showID, serverEpisodeID: "newest", publishedAt: Date(timeIntervalSince1970: 200))
    let older = try await fixture.insertEpisode(
      itemID: showID, serverEpisodeID: "older", publishedAt: Date(timeIntervalSince1970: 100))
    try fixture.insertCompletedDownload(itemID: showID, episodeID: newest, bytes: 100)
    try fixture.insertCompletedDownload(itemID: showID, episodeID: older, bytes: 100)

    let candidates = try await fixture.store.fetchCandidates()

    #expect(candidates.map(\.podcastEpisodeId) == [older])
  }

  @Test(arguments: [PodcastShowAutoDownloadOverride.disabled, .inherit])
  func disabledDownloadsOrZeroKeepLatestLeaveTheNewestEpisodeEligible(
    override: PodcastShowAutoDownloadOverride
  ) async throws {
    let database = try AppDatabase.inMemory()
    let fixture = try await Fixture(database: database)
    let showID = try await fixture.insertItem(serverItemID: "show", mediaKind: "podcast")
    try await fixture.insertGlobalPodcastSettings(keepLatestCount: 1)
    let episodeID = try await fixture.insertEpisode(itemID: showID, serverEpisodeID: "newest")
    try fixture.insertCompletedDownload(itemID: showID, episodeID: episodeID, bytes: 123)
    #expect(try await fixture.store.fetchCandidates().isEmpty)

    let settings = PodcastShowSettingsRecord(
      itemId: showID, accountId: fixture.accountID, autoDownloadOverride: override,
      keepLatestOverride: override == .inherit ? 0 : nil)
    try await database.writeAsync { db in try settings.save(db) }

    let candidates = try await fixture.store.fetchCandidates()
    #expect(candidates.map(\.podcastEpisodeId) == [episodeID])
    #expect(candidates.map(\.byteTotal) == [123])
  }

  @Test func ebookDownloadsAreNeverCandidates() async throws {
    let database = try AppDatabase.inMemory()
    let fixture = try await Fixture(database: database)
    let itemID = try await fixture.insertItem(serverItemID: "ebook")
    try fixture.insertCompletedDownload(itemID: itemID, bytes: 100, mediaKind: .ebook)

    #expect(try await fixture.store.fetchCandidates().isEmpty)
  }

  @Test func queuedAfterSelectionIsRejectedByAtomicClaim() async throws {
    let database = try AppDatabase.inMemory()
    let fixture = try await Fixture(database: database)
    let itemID = try await fixture.insertItem(serverItemID: "book")
    try fixture.insertCompletedDownload(itemID: itemID, bytes: 100)
    let selected = try #require(try await fixture.store.fetchCandidates().first)

    try await fixture.insertQueueEntry(itemID: itemID)

    #expect(try await fixture.store.claimUnion(targetBytes: selected.byteTotal).isEmpty)
    let row = try #require(try fixture.downloadStore.fetchAll().first)
    #expect(row.state == .completed)
  }

  @Test func startsPlayingAfterSelectionIsRejectedByAtomicClaim() async throws {
    let database = try AppDatabase.inMemory()
    let fixture = try await Fixture(database: database)
    let showID = try await fixture.insertItem(serverItemID: "show", mediaKind: "podcast")
    let episodeID = try await fixture.insertEpisode(itemID: showID, serverEpisodeID: "episode")
    try fixture.insertCompletedDownload(itemID: showID, episodeID: episodeID, bytes: 100)
    let selected = try #require(try await fixture.store.fetchCandidates().first)

    try await fixture.insertPlaybackSession(itemID: showID, episodeID: episodeID)

    #expect(try await fixture.store.claimUnion(targetBytes: selected.byteTotal).isEmpty)
  }

  @Test func tombstonedEpisodeSortsBeforeUserVisibleDownload() async throws {
    let database = try AppDatabase.inMemory()
    let fixture = try await Fixture(database: database)
    let showID = try await fixture.insertItem(serverItemID: "show", mediaKind: "podcast")
    let tombstoned = try await fixture.insertEpisode(
      itemID: showID, serverEpisodeID: "gone", softDeleted: true)
    let visible = try await fixture.insertEpisode(
      itemID: showID, serverEpisodeID: "visible", softDeleted: false)
    try fixture.insertCompletedDownload(itemID: showID, episodeID: tombstoned, bytes: 100)
    try fixture.insertCompletedDownload(itemID: showID, episodeID: visible, bytes: 100)

    let candidates = try await fixture.store.fetchCandidates()

    #expect(candidates.map(\.podcastEpisodeId) == [tombstoned, visible])
    #expect(candidates.first?.isTombstoned == true)
    let claimed = try await fixture.store.claimUnion(targetBytes: 100)
    #expect(claimed.map(\.podcastEpisodeId) == [tombstoned])
  }

  @Test func tombstonedEpisodeWithLiveTransferIsNotCandidate() async throws {
    let database = try AppDatabase.inMemory()
    let fixture = try await Fixture(database: database)
    let showID = try await fixture.insertItem(serverItemID: "show", mediaKind: "podcast")
    let episodeID = try await fixture.insertEpisode(
      itemID: showID, serverEpisodeID: "gone", softDeleted: true)
    try fixture.insertCompletedDownload(itemID: showID, episodeID: episodeID, bytes: 100)
    try fixture.insertInFlightDownload(
      itemID: showID, episodeID: episodeID, holdReason: .waitingForWiFi)

    #expect(try await fixture.store.fetchCandidates().isEmpty)
  }

  /// A companion PDF held for Wi-Fi is not the book's
  /// own transfer, so it must not pin a finished audiobook on disk.
  @Test func aHeldSupplementDoesNotProtectItsAudiobook() async throws {
    let database = try AppDatabase.inMemory()
    let fixture = try await Fixture(database: database)
    let itemID = try await fixture.insertItem(serverItemID: "book")
    try fixture.insertCompletedDownload(itemID: itemID, bytes: 100)
    try fixture.insertInFlightDownload(
      itemID: itemID, holdReason: .waitingForWiFi, mediaKind: .supplement)

    #expect(try await fixture.store.fetchCandidates().map(\.itemId) == [itemID])
  }

  /// The PDF goes with its audiobook: it counts towards the bytes freed and is claimed with it.
  @Test func evictionTakesTheSupplementWithTheAudio() async throws {
    let database = try AppDatabase.inMemory()
    let fixture = try await Fixture(database: database)
    let itemID = try await fixture.insertItem(serverItemID: "book")
    let audioID = try fixture.insertCompletedDownload(itemID: itemID, bytes: 100)
    let pdfID = try fixture.insertCompletedDownload(itemID: itemID, bytes: 20, mediaKind: .supplement)

    #expect(try await fixture.store.fetchCandidates().first?.byteTotal == 120)
    let claimed = try await fixture.store.claimUnion(targetBytes: 50)
    #expect(Set(claimed.map(\.downloadId)) == [audioID, pdfID])
  }

  @Test func claimMarksTheSelectedRowsAndReturnsPreMarkByteTotals() async throws {
    let database = try AppDatabase.inMemory()
    let fixture = try await Fixture(database: database)
    let first = try await fixture.insertItem(serverItemID: "first")
    let second = try await fixture.insertItem(serverItemID: "second")
    let firstID = try fixture.insertCompletedDownload(itemID: first, bytes: 100)
    let secondID = try fixture.insertCompletedDownload(itemID: second, bytes: 200)

    let claimed = try await fixture.store.claimUnion(targetBytes: 250)

    #expect(claimed.map(\.downloadId) == [firstID, secondID])
    #expect(claimed.map(\.bytes) == [100, 200])
    let rows = try fixture.downloadStore.fetchAll().sorted { ($0.id ?? 0) < ($1.id ?? 0) }
    #expect(rows.map(\.state) == [.deleting, .deleting])
  }

  @Test("union candidates order and claim preserve source identity and byte target")
  func unionCandidatesClaimABSAndRSSRows() async throws {
    let database = try AppDatabase.inMemory()
    let fixture = try await Fixture(database: database)
    let absItemID = try await fixture.insertItem(serverItemID: "abs")
    let absDownloadID = try fixture.insertCompletedDownload(itemID: absItemID, bytes: 100)
    let rss = try await fixture.insertRSSDownload(key: "rss", bytes: 200)

    let candidates = try await fixture.store.fetchCandidates()
    #expect(
      candidates.contains {
        $0.source == .abs && $0.itemId == absItemID && $0.downloadId == nil
      })
    #expect(
      candidates.contains {
        $0.source == .rss && $0.itemId == rss.feedID && $0.podcastEpisodeId == rss.episodeID
      })

    let claimed = try await fixture.store.claimUnion(targetBytes: 250)
    #expect(claimed.map(\.bytes).reduce(0, +) == 300)
    #expect(
      claimed.contains {
        $0.source == .abs && $0.downloadId == absDownloadID && $0.identity.source == .abs
      })
    #expect(
      claimed.contains {
        $0.source == .rss && $0.downloadId == rss.downloadID && $0.identity.source == .rss
      })
    #expect(try fixture.downloadStore.fetch(downloadId: absDownloadID)?.state == .deleting)
    #expect(try await fixture.rssStore.fetchAsync(downloadId: rss.downloadID)?.state == .deleting)
  }

  @Test("a store with no account selects and claims RSS rows only")
  func aStoreWithNoAccountSelectsAndClaimsRSSRowsOnly() async throws {
    let database = try AppDatabase.inMemory()
    let fixture = try await Fixture(database: database)
    let absItemID = try await fixture.insertItem(serverItemID: "abs")
    let absDownloadID = try fixture.insertCompletedDownload(itemID: absItemID, bytes: 100)
    let rss = try await fixture.insertRSSDownload(key: "rss", bytes: 200)
    let store = StorageEvictionStore(database: database, accountId: nil)

    let candidates = try await store.fetchCandidates()
    #expect(candidates.map(\.source) == [.rss])
    #expect(candidates.map(\.podcastEpisodeId) == [rss.episodeID])

    let claimed = try await store.claimUnion(targetBytes: 250)
    #expect(claimed.map(\.source) == [.rss])
    #expect(claimed.map(\.downloadId) == [rss.downloadID])
    #expect(claimed.map(\.bytes) == [200])
    #expect(try fixture.downloadStore.fetch(downloadId: absDownloadID)?.state == .completed)
    #expect(try await fixture.rssStore.fetchAsync(downloadId: rss.downloadID)?.state == .deleting)
  }

  @Test("RSS queue and active playback exclusions protect otherwise eligible episodes")
  func unionExcludesQueuedAndActiveRSSDownloads() async throws {
    let database = try AppDatabase.inMemory()
    let fixture = try await Fixture(database: database)
    let queued = try await fixture.insertRSSDownload(key: "queued", bytes: 100)
    try await fixture.insertRSSQueueEntry(episodeID: queued.episodeID)
    #expect(
      try await fixture.store.fetchCandidates().contains {
        $0.source == .rss && $0.podcastEpisodeId == queued.episodeID
      } == false)

    let active = try await fixture.insertRSSDownload(key: "active", bytes: 100)
    let activeStore = StorageEvictionStore(
      database: database, accountId: fixture.accountID, activeRSSEpisodeIDs: [active.episodeID])
    #expect(
      try await activeStore.fetchCandidates().contains {
        $0.source == .rss && $0.podcastEpisodeId == active.episodeID
      } == false)
  }

  @Test("RSS keep-latest protects a manual row while older storage remains eligible")
  func rssKeepLatestProtectsManualRow() async throws {
    let database = try AppDatabase.inMemory()
    let fixture = try await Fixture(database: database)
    let feedID = try await fixture.insertRSSFeed(title: "retention")
    let newest = try await fixture.insertRSSDownload(
      key: "newest", bytes: 100, publishedAt: Date(timeIntervalSince1970: 200), origin: .manual,
      feedID: feedID)
    let older = try await fixture.insertRSSDownload(
      key: "older", bytes: 100, publishedAt: Date(timeIntervalSince1970: 100), origin: .automatic,
      feedID: feedID)
    try await RSSFeedSettingsStore(database: database).setKeepLatestOverride(
      feedId: feedID, count: 1)

    let candidates = try await fixture.store.fetchCandidates()
    #expect(candidates.contains { $0.podcastEpisodeId == newest.episodeID } == false)
    #expect(
      candidates.contains {
        $0.source == .rss && $0.podcastEpisodeId == older.episodeID
      })
  }
}
