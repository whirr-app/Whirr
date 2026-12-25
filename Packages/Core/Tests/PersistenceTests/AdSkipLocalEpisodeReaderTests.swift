import Foundation
import GRDB
import Testing

@testable import Persistence

/// `AdSkipLocalEpisodeReader`: the presence rule decides which downloaded episodes the ad-skip
/// coordinator may analyse.
@Suite struct AdSkipLocalEpisodeReaderTests {
  private let root = URL(fileURLWithPath: "/tmp/whirr-downloads", isDirectory: true)

  // MARK: - Fixtures

  private func reader(_ database: AppDatabase) -> AdSkipLocalEpisodeReader {
    AdSkipLocalEpisodeReader(database: database, downloadsRootURL: root)
  }

  private func absAccount(_ database: AppDatabase, userId: String) async throws -> Int64 {
    try await database.writeAsync { db in
      var account = AccountRecord(
        clientUUID: UUID().uuidString, serverBaseURL: "https://example.com",
        serverUserId: userId, serverVersion: "2.10.0")
      try account.insert(db)
      return try #require(account.id)
    }
  }

  /// Seeds a show and episode (or an audiobook when `episodeID` is nil) with one download per
  /// state; returns the download row ids.
  @discardableResult
  private func seedABS(
    _ database: AppDatabase, accountId: Int64, itemID: String, episodeID: String?,
    states: [DownloadState], language: String? = nil
  ) async throws -> [Int64] {
    try await database.writeAsync { db in
      var library = LibraryRecord(
        accountId: accountId, serverLibraryId: "lib-\(itemID)", mediaType: "podcast", name: "L")
      try library.insert(db)
      var item = ItemRecord(
        accountId: accountId, libraryId: try #require(library.id), serverItemId: itemID,
        mediaKind: episodeID == nil ? "book" : "podcast", title: "Show", sortTitle: "show",
        podcastLanguage: language)
      try item.insert(db)
      var episodeRowID: Int64?
      if let episodeID {
        var episode = PodcastEpisodeRecord(
          accountId: accountId, itemId: try #require(item.id), serverEpisodeId: episodeID,
          title: "Episode", lastSeenGeneration: 1)
        try episode.insert(db)
        episodeRowID = episode.id
      }
      var ids: [Int64] = []
      for (index, state) in states.enumerated() {
        var download = DownloadRecord(
          accountId: accountId, itemId: try #require(item.id), podcastEpisodeId: episodeRowID,
          serverFileIno: "ino-\(index)", orderIndex: index,
          destinationRelativePath: "\(accountId)/\(itemID)/\(episodeID ?? "book")-\(index).mp3",
          expectedBytes: 10, expectedMimeType: "audio/mpeg", fileDurationSeconds: 1,
          receivedBytes: 0, state: state, origin: .manual, mediaKind: .audio)
        try download.insert(db)
        ids.append(try #require(download.id))
      }
      return ids
    }
  }

  private struct RSSSeed {
    var feedID: Int64
    var episodeRowID: Int64
    var downloadID: Int64
  }

  private func seedRSS(
    _ database: AppDatabase, suffix: String, state: DownloadState, language: String? = nil
  ) async throws -> RSSSeed {
    let feedID = try await RSSFeedStore(database: database).subscribe(
      feedURL: URL(string: "https://example.com/\(suffix).xml")!, title: suffix, author: nil,
      synopsis: nil, artworkURL: nil, subscribedAt: Date())
    try await database.writeAsync { db in
      try db.execute(
        sql: "UPDATE rssFeed SET language = ? WHERE id = ?", arguments: [language, feedID])
    }
    let episodes = RSSEpisodeStore(database: database)
    _ = try await episodes.applyRefresh(
      feedId: feedID,
      episodes: [
        RSSEpisodeUpsert(
          identityKey: suffix, title: "Native episode", enclosureURL: URL(string: "https://example.com/\(suffix).mp3")!,
          enclosureType: "audio/mpeg", declaredBytes: 10)
      ])
    let episode = try #require(await episodes.fetchEpisode(feedId: feedID, identityKey: suffix))
    let episodeRowID = try #require(episode.id)
    let download = try await RSSDownloadStore(database: database).claimOrCreateAsync(
      episodeId: episodeRowID)
    try await database.writeAsync { db in
      try db.execute(
        sql: "UPDATE rssDownload SET state = ? WHERE id = ?",
        arguments: [state.rawValue, download.id])
    }
    return RSSSeed(feedID: feedID, episodeRowID: episodeRowID, downloadID: try #require(download.id))
  }

  private func seedAttempt(
    _ database: AppDatabase, accountId: Int64, seed: RSSSeed, identityKey: String,
    serverItemID: String?, serverEpisodeID: String?
  ) async throws {
    try await database.writeAsync { db in
      try db.execute(
        sql: """
          INSERT INTO nativeEpisodeServerSaveAttempt
            (accountId, accountClientUUID, accountServerIdentityFingerprint, feedId, episodeId,
             episodeIdentityKey, serverItemId, serverEpisodeId, state, createdAt, updatedAt)
          VALUES (?, 'uuid', ?, ?, ?, ?, ?, ?, 'confirmed', ?, ?)
          """,
        arguments: [
          accountId, String(repeating: "a", count: 64), seed.feedID, seed.episodeRowID,
          identityKey, serverItemID, serverEpisodeID, Date(), Date(),
        ])
    }
  }

  private func absIdentity(_ account: Int64, _ item: String, _ episode: String)
    -> AdSkipEpisodeIdentity
  {
    AdSkipEpisodeIdentity(source: .abs, accountId: account, itemID: item, episodeID: episode)
  }

  // MARK: - ABS

  @Test func aCompletedABSEpisodeIsIncluded() async throws {
    let database = try AppDatabase.inMemory()
    let account = try await absAccount(database, userId: "u1")
    try await seedABS(
      database, accountId: account, itemID: "it1", episodeID: "ep1", states: [.completed],
      language: "en-GB")
    let result = try await reader(database).localEpisodes()
    #expect(
      result == [
        AdSkipLocalEpisode(
          identity: absIdentity(account, "it1", "ep1"),
          fileURL: root.appendingPathComponent("\(account)/it1/ep1-0.mp3"),
          languageTag: "en-GB", showTitle: "Show", linkedIdentities: [], episodeTitle: "Episode")
      ])
  }

  @Test func aPartialABSEpisodeIsExcluded() async throws {
    let database = try AppDatabase.inMemory()
    let account = try await absAccount(database, userId: "u1")
    try await seedABS(
      database, accountId: account, itemID: "it1", episodeID: "ep1", states: [.downloading])
    #expect(try await reader(database).localEpisodes().isEmpty)
  }

  @Test func aDeletingOnlyEpisodeIsExcluded() async throws {
    let database = try AppDatabase.inMemory()
    let account = try await absAccount(database, userId: "u1")
    try await seedABS(
      database, accountId: account, itemID: "it1", episodeID: "ep1", states: [.deleting])
    #expect(try await reader(database).localEpisodes().isEmpty)
  }

  @Test func aDeletingRowBesideACompletedRowIsIgnored() async throws {
    let database = try AppDatabase.inMemory()
    let account = try await absAccount(database, userId: "u1")
    try await seedABS(
      database, accountId: account, itemID: "it1", episodeID: "ep1",
      states: [.deleting, .completed])
    let result = try await reader(database).localEpisodes()
    #expect(result.map(\.identity) == [absIdentity(account, "it1", "ep1")])
    #expect(result.first?.fileURL == root.appendingPathComponent("\(account)/it1/ep1-1.mp3"))
  }

  @Test func twoLiveCompletedRowsAreExcluded() async throws {
    let database = try AppDatabase.inMemory()
    let account = try await absAccount(database, userId: "u1")
    try await seedABS(
      database, accountId: account, itemID: "it1", episodeID: "ep1",
      states: [.completed, .completed])
    #expect(try await reader(database).localEpisodes().isEmpty)
  }

  @Test func anAudiobookDownloadIsExcluded() async throws {
    let database = try AppDatabase.inMemory()
    let account = try await absAccount(database, userId: "u1")
    try await seedABS(
      database, accountId: account, itemID: "book1", episodeID: nil, states: [.completed])
    #expect(try await reader(database).localEpisodes().isEmpty)
  }

  @Test func twoAccountsWithTheSameServerIdsGiveTwoIdentities() async throws {
    let database = try AppDatabase.inMemory()
    let first = try await absAccount(database, userId: "u1")
    let second = try await absAccount(database, userId: "u2")
    try await seedABS(
      database, accountId: second, itemID: "it1", episodeID: "ep1", states: [.completed])
    try await seedABS(
      database, accountId: first, itemID: "it1", episodeID: "ep1", states: [.completed])
    let result = try await reader(database).localEpisodes()
    #expect(
      result.map(\.identity) == [absIdentity(first, "it1", "ep1"), absIdentity(second, "it1", "ep1")]
    )
    #expect(result[0].fileURL != result[1].fileURL)
  }

  // MARK: - RSS

  @Test func aCompletedRSSEpisodeIsIncludedWithLanguageTitleAndURL() async throws {
    let database = try AppDatabase.inMemory()
    let seed = try await seedRSS(database, suffix: "show", state: .completed, language: "de")
    let relativePath = try await database.readAsync { db in
      try String.fetchOne(
        db, sql: "SELECT relativePath FROM rssDownload WHERE id = ?", arguments: [seed.downloadID])
    }
    // Subscribing records the feed URL's fingerprint.
    let fingerprint = try await database.readAsync { db in
      try String.fetchOne(
        db, sql: "SELECT podcastFeedFingerprint FROM rssFeed WHERE id = ?", arguments: [seed.feedID])
    }
    #expect(fingerprint != nil)
    let result = try await reader(database).localEpisodes()
    #expect(
      result == [
        AdSkipLocalEpisode(
          identity: AdSkipEpisodeIdentity(
            source: .rss, accountId: nil,
            itemID: try #require(PodcastSourceIdentity.rss(feedId: seed.feedID)?.itemId),
            episodeID: "show"),
          fileURL: root.appendingPathComponent(try #require(relativePath)),
          languageTag: "de", showTitle: "show", linkedIdentities: [], feedFingerprint: fingerprint,
          episodeTitle: "Native episode")
      ])
  }

  @Test func aNonCompletedRSSEpisodeIsExcluded() async throws {
    let database = try AppDatabase.inMemory()
    _ = try await seedRSS(database, suffix: "a", state: .downloading)
    _ = try await seedRSS(database, suffix: "b", state: .deleting)
    #expect(try await reader(database).localEpisodes().isEmpty)
  }

  @Test func saveAttemptsWithServerIdsLinkAndOthersDoNot() async throws {
    let database = try AppDatabase.inMemory()
    let first = try await absAccount(database, userId: "u1")
    let second = try await absAccount(database, userId: "u2")
    let seed = try await seedRSS(database, suffix: "show", state: .completed)
    try await seedAttempt(
      database, accountId: second, seed: seed, identityKey: "show", serverItemID: "srv-item",
      serverEpisodeID: "srv-ep")
    try await seedAttempt(
      database, accountId: first, seed: seed, identityKey: "show", serverItemID: "srv-item",
      serverEpisodeID: "srv-ep")
    try await seedAttempt(
      database, accountId: first, seed: seed, identityKey: "show", serverItemID: "srv-item",
      serverEpisodeID: "srv-ep")
    try await seedAttempt(
      database, accountId: first, seed: seed, identityKey: "show", serverItemID: "other",
      serverEpisodeID: nil)
    let result = try await reader(database).localEpisodes()
    #expect(
      result.first?.linkedIdentities == [
        absIdentity(first, "srv-item", "srv-ep"), absIdentity(second, "srv-item", "srv-ep"),
      ])
  }

  @Test func anAttemptWithoutServerIdsDoesNotLink() async throws {
    let database = try AppDatabase.inMemory()
    let account = try await absAccount(database, userId: "u1")
    let seed = try await seedRSS(database, suffix: "show", state: .completed)
    try await seedAttempt(
      database, accountId: account, seed: seed, identityKey: "show", serverItemID: nil,
      serverEpisodeID: nil)
    #expect(try await reader(database).localEpisodes().first?.linkedIdentities == [])
  }

  /// One show followed through both sources is one show, joined on the feed's fingerprint.
  /// A value that is not a fingerprint joins nothing.
  @Test func bothSourcesCarryTheirShowsFeedFingerprint() async throws {
    let database = try AppDatabase.inMemory()
    let account = try await absAccount(database, userId: "u1")
    try await seedABS(database, accountId: account, itemID: "it1", episodeID: "ep1", states: [.completed])
    try await seedABS(database, accountId: account, itemID: "it2", episodeID: "ep2", states: [.completed])
    let seed = try await seedRSS(database, suffix: "show", state: .completed)
    let fingerprint = String(repeating: "0123456789abcdef", count: 4)
    try await database.writeAsync { db in
      try db.execute(
        sql: "UPDATE item SET podcastFeedFingerprint = ? WHERE serverItemId = 'it1'",
        arguments: [fingerprint])
      try db.execute(
        sql: "UPDATE item SET podcastFeedFingerprint = 'not-a-fingerprint' WHERE serverItemId = 'it2'")
      try db.execute(
        sql: "UPDATE rssFeed SET podcastFeedFingerprint = ? WHERE id = ?",
        arguments: [fingerprint, seed.feedID])
    }
    let result = try await reader(database).localEpisodes()
    #expect(result.map(\.feedFingerprint) == [fingerprint, nil, fingerprint])
  }

  @Test func absSortsBeforeRSS() async throws {
    let database = try AppDatabase.inMemory()
    _ = try await seedRSS(database, suffix: "show", state: .completed)
    let account = try await absAccount(database, userId: "u1")
    try await seedABS(
      database, accountId: account, itemID: "it1", episodeID: "ep1", states: [.completed])
    #expect(try await reader(database).localEpisodes().map(\.identity.source) == [.abs, .rss])
  }

  // MARK: - Observation

  @Test func observationEmitsAgainWhenADownloadCompletes() async throws {
    let database = try AppDatabase.inMemory()
    let account = try await absAccount(database, userId: "u1")
    let ids = try await seedABS(
      database, accountId: account, itemID: "it1", episodeID: "ep1", states: [.downloading])
    var iterator = reader(database).observeLocalEpisodes().makeAsyncIterator()
    #expect(await iterator.next() == [])
    try await database.writeAsync { db in
      try db.execute(
        sql: "UPDATE download SET state = 'completed' WHERE id = ?", arguments: [ids[0]])
    }
    let updated = await iterator.next()
    #expect(updated?.map(\.identity) == [absIdentity(account, "it1", "ep1")])
  }

  // MARK: - Outstanding downloads

  @Test func outstandingDownloadsReportEachEpisodesLanguage() async throws {
    let database = try AppDatabase.inMemory()
    let account = try await absAccount(database, userId: "u1")
    try await seedABS(
      database, accountId: account, itemID: "it1", episodeID: "ep1", states: [.pending],
      language: "en")
    try await seedABS(
      database, accountId: account, itemID: "it2", episodeID: "ep2", states: [.interrupted],
      language: "fr")
    _ = try await seedRSS(database, suffix: "a", state: .downloading, language: "en-GB")
    _ = try await seedRSS(database, suffix: "b", state: .pending)

    let tags = try await reader(database).outstandingDownloadLanguageTags()

    #expect(tags.sorted { ($0 ?? "") < ($1 ?? "") } == [nil, "en", "en-GB", "fr"])
  }

  @Test func finishedOrStoppedDownloadsAreNotOutstanding() async throws {
    let database = try AppDatabase.inMemory()
    let account = try await absAccount(database, userId: "u1")
    try await seedABS(
      database, accountId: account, itemID: "it1", episodeID: "ep1",
      states: [.completed, .failed, .paused, .pausedAuth, .deleting])
    try await seedABS(
      database, accountId: account, itemID: "book", episodeID: nil, states: [.downloading])
    _ = try await seedRSS(database, suffix: "a", state: .completed)
    _ = try await seedRSS(database, suffix: "b", state: .failed)

    #expect(try await reader(database).outstandingDownloadLanguageTags().isEmpty)
  }

  /// A failed row waiting for its automatic retry is still on its way, so it keeps the same-night
  /// chain alive; a failed row with no deadline does not.
  @Test func aFailedDownloadAwaitingAnAutomaticRetryIsOutstanding() async throws {
    let database = try AppDatabase.inMemory()
    let account = try await absAccount(database, userId: "u1")
    let deadline = Date(timeIntervalSince1970: 1_790_000_000)
    let waiting = try await seedABS(
      database, accountId: account, itemID: "it1", episodeID: "ep1", states: [.failed], language: "en")
    try await seedABS(
      database, accountId: account, itemID: "it2", episodeID: "ep2", states: [.failed], language: "fr")
    let rssWaiting = try await seedRSS(database, suffix: "a", state: .failed, language: "de")
    _ = try await seedRSS(database, suffix: "b", state: .failed, language: "es")
    try await database.writeAsync { db in
      try db.execute(
        sql: "UPDATE download SET autoRetryNotBefore = ? WHERE id = ?", arguments: [deadline, waiting[0]])
      try db.execute(
        sql: "UPDATE rssDownload SET autoRetryNotBefore = ? WHERE id = ?",
        arguments: [deadline, rssWaiting.downloadID])
    }

    let tags = try await reader(database).outstandingDownloadLanguageTags()

    #expect(tags.sorted { ($0 ?? "") < ($1 ?? "") } == ["de", "en"])
  }

  // MARK: - Overnight hints

  private func setABSProgress(
    _ database: AppDatabase, accountId: Int64, episodeID: String, currentTime: Double,
    finished: Bool, serverUpdatedAt: Date?, lastListenedAt: Date?, publishedAt: Date?
  ) async throws {
    try await database.writeAsync { db in
      let row = try #require(
        try Row.fetchOne(
          db, sql: "SELECT id, itemId FROM podcastEpisode WHERE serverEpisodeId = ?",
          arguments: [episodeID]))
      let episodeRowID: Int64 = row["id"]
      let itemRowID: Int64 = row["itemId"]
      try db.execute(
        sql: "UPDATE podcastEpisode SET publishedAt = ? WHERE id = ?",
        arguments: [publishedAt, episodeRowID])
      try db.execute(
        sql: """
          INSERT INTO mediaProgress
            (accountId, itemId, podcastEpisodeId, currentTime, isFinished, serverUpdatedAt,
             lastListenedAt, hideFromContinueListening, localSequence, origin, originKey)
          VALUES (?, ?, ?, ?, ?, ?, ?, 0, 1, 'server', 'server')
          """,
        arguments: [
          accountId, itemRowID, episodeRowID, currentTime, finished, serverUpdatedAt,
          lastListenedAt,
        ])
    }
  }

  @Test func overnightHintsReportABSProgressAndPublishedDates() async throws {
    let database = try AppDatabase.inMemory()
    let account = try await absAccount(database, userId: "u1")
    let listened = Date(timeIntervalSince1970: 1_790_000_000)
    let pulled = Date(timeIntervalSince1970: 1_780_000_000)
    let published = Date(timeIntervalSince1970: 1_770_000_000)
    for (item, episode) in [("it1", "ep1"), ("it2", "ep2"), ("it3", "ep3"), ("it4", "ep4")] {
      try await seedABS(
        database, accountId: account, itemID: item, episodeID: episode, states: [.completed])
    }
    try await setABSProgress(
      database, accountId: account, episodeID: "ep1", currentTime: 120, finished: false,
      serverUpdatedAt: pulled, lastListenedAt: listened, publishedAt: published)
    try await setABSProgress(
      database, accountId: account, episodeID: "ep2", currentTime: 60, finished: false,
      serverUpdatedAt: pulled, lastListenedAt: nil, publishedAt: nil)
    try await setABSProgress(
      database, accountId: account, episodeID: "ep3", currentTime: 900, finished: true,
      serverUpdatedAt: pulled, lastListenedAt: nil, publishedAt: published)

    let hints = try await reader(database).overnightHints()

    #expect(
      hints[absIdentity(account, "it1", "ep1")]
        == AdSkipOvernightHint(
          isInProgress: true, isFinished: false, lastPlayedAt: listened, publishedAt: published))
    #expect(hints[absIdentity(account, "it2", "ep2")]?.lastPlayedAt == pulled)
    #expect(hints[absIdentity(account, "it3", "ep3")]?.isInProgress == false)
    #expect(hints[absIdentity(account, "it3", "ep3")]?.isFinished == true)
    #expect(
      hints[absIdentity(account, "it4", "ep4")]
        == AdSkipOvernightHint(
          isInProgress: false, isFinished: false, lastPlayedAt: nil, publishedAt: nil))
  }

  @Test func overnightHintsReportRSSStateAndSkipUnfinishedDownloads() async throws {
    let database = try AppDatabase.inMemory()
    let updated = Date(timeIntervalSince1970: 1_790_000_000)
    let published = Date(timeIntervalSince1970: 1_770_000_000)
    let started = try await seedRSS(database, suffix: "a", state: .completed)
    let finished = try await seedRSS(database, suffix: "b", state: .completed)
    _ = try await seedRSS(database, suffix: "c", state: .downloading)
    try await database.writeAsync { db in
      try db.execute(
        sql: "UPDATE rssEpisode SET publishedAt = ? WHERE id = ?",
        arguments: [published, started.episodeRowID])
      for (seed, position, done) in [(started, 30.0, false), (finished, 0.0, true)] {
        try db.execute(
          sql: """
            INSERT INTO rssEpisodeState (episodeId, position, finished, localSequence, updatedAt)
            VALUES (?, ?, ?, 1, ?)
            """,
          arguments: [seed.episodeRowID, position, done, updated])
      }
    }

    let hints = try await reader(database).overnightHints()
    let local = try await reader(database).localEpisodes().map(\.identity)

    #expect(Set(hints.keys) == Set(local))
    #expect(hints.count == 2)
    let startedHint = try #require(hints.first { $0.key.episodeID == "a" }?.value)
    #expect(
      startedHint
        == AdSkipOvernightHint(
          isInProgress: true, isFinished: false, lastPlayedAt: updated, publishedAt: published))
    let finishedHint = try #require(hints.first { $0.key.episodeID == "b" }?.value)
    #expect(
      finishedHint
        == AdSkipOvernightHint(
          isInProgress: false, isFinished: true, lastPlayedAt: nil, publishedAt: nil))
  }
}
