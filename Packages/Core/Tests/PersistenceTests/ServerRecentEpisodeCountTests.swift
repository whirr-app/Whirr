import Foundation
import GRDB
import TestSupport
import Testing

@testable import Persistence

/// The Audiobookshelf episode-badge count (B5): unstarted, unfinished live episodes of the active
/// account's visible shows, published inside the 30-day window, counted from local rows only.
@Suite(.timeLimit(.minutes(1))) struct ServerRecentEpisodeCountTests {
  private let day: TimeInterval = 24 * 60 * 60
  private let baseline = Date(timeIntervalSince1970: 1_800_000_000)

  @Test("only releases after the window's lower bound count, keyed by the show's server id")
  func countsRecentReleasesPerShow() async throws {
    let fixture = try await Fixture()
    let show = try await fixture.show("show-a")
    let backlog = (0..<40).map { ("old\($0)", baseline.addingTimeInterval(-Double($0 + 1) * 60)) }
    for (key, date) in backlog { try await fixture.episode(key, show: show, publishedAt: date) }
    try await fixture.episode("new1", show: show, publishedAt: baseline.addingTimeInterval(day))
    try await fixture.episode("new2", show: show, publishedAt: baseline.addingTimeInterval(2 * day))
    try await fixture.episode("undated", show: show, publishedAt: nil)

    let result = try #require(await first(fixture.reading().observeRecentUnplayedEpisodes(in: window(3))))
    #expect(result.counts == ["show-a": 2])
    #expect(result.nextBoundary == baseline.addingTimeInterval(31 * day))
  }

  @Test("a started or finished episode leaves the count; a zero position stays in it")
  func playbackChangesTheCount() async throws {
    let fixture = try await Fixture()
    let show = try await fixture.show("show-a")
    let started = try await fixture.episode("started", show: show, publishedAt: baseline.addingTimeInterval(day))
    let finished = try await fixture.episode("finished", show: show, publishedAt: baseline.addingTimeInterval(day))
    let reset = try await fixture.episode("reset", show: show, publishedAt: baseline.addingTimeInterval(day))
    try await fixture.episode("fresh", show: show, publishedAt: baseline.addingTimeInterval(day))
    try await fixture.progress(show: show, episode: started, currentTime: 12, isFinished: false)
    try await fixture.progress(show: show, episode: finished, currentTime: 0, isFinished: true)
    try await fixture.progress(show: show, episode: reset, currentTime: 0, isFinished: false)

    let result = try #require(await first(fixture.reading().observeRecentUnplayedEpisodes(in: window(3))))
    #expect(result.counts == ["show-a": 2])
  }

  @Test("hidden, removed, empty and other-account shows are absent; a show with nothing recent is zero")
  func onlyTheActiveAccountsVisibleShowsCount() async throws {
    let fixture = try await Fixture()
    let quiet = try await fixture.show("quiet")
    let removed = try await fixture.show("removed", softDeleted: true)
    let empty = try await fixture.show("empty", serverEpisodeCount: 0)
    let excludedLibrary = try await fixture.library("hidden", isIncluded: false)
    let hidden = try await fixture.show("hidden-show", library: excludedLibrary)
    let otherAccount = try await fixture.otherAccountShow("elsewhere")
    let live = try await fixture.show("live")
    for show in [removed, empty, hidden, otherAccount, live] {
      try await fixture.episode("e\(show)", show: show, publishedAt: baseline.addingTimeInterval(day))
    }
    try await fixture.episode("gone", show: live, publishedAt: baseline.addingTimeInterval(day), softDeleted: true)
    try await fixture.episode("old", show: quiet, publishedAt: baseline.addingTimeInterval(-day))

    let result = try #require(await first(fixture.reading().observeRecentUnplayedEpisodes(in: window(3))))
    #expect(result.counts == ["quiet": 0, "live": 1])
  }

  @Test("another account's progress on the same episode row does not uncount it")
  func progressIsScopedToTheAccount() async throws {
    let fixture = try await Fixture()
    let show = try await fixture.show("show-a")
    let episode = try await fixture.episode("new", show: show, publishedAt: baseline.addingTimeInterval(day))
    try await fixture.progress(
      show: show, episode: episode, currentTime: 30, isFinished: false, accountId: fixture.otherAccountID)

    let result = try #require(await first(fixture.reading().observeRecentUnplayedEpisodes(in: window(3))))
    #expect(result.counts == ["show-a": 1])
  }

  @Test("a release ages out and a future-dated one arrives at the next boundary")
  func boundariesFollowTheWindow() async throws {
    let fixture = try await Fixture()
    let show = try await fixture.show("show-a")
    try await fixture.episode("now", show: show, publishedAt: baseline.addingTimeInterval(2 * day))
    try await fixture.episode("soon", show: show, publishedAt: baseline.addingTimeInterval(5 * day))

    let before = try #require(await first(fixture.reading().observeRecentUnplayedEpisodes(in: window(3))))
    #expect(before.counts == ["show-a": 1])
    #expect(before.nextBoundary == baseline.addingTimeInterval(5 * day))

    let after = try #require(await first(fixture.reading().observeRecentUnplayedEpisodes(in: window(33))))
    #expect(after.counts == ["show-a": 1])
    #expect(after.nextBoundary == baseline.addingTimeInterval(35 * day))
  }

  @Test("the combined reader returns server and followed shows in one emission")
  func combinedReaderMergesBothSources() async throws {
    let fixture = try await Fixture()
    let show = try await fixture.show("show-a")
    try await fixture.episode("server", show: show, publishedAt: baseline.addingTimeInterval(4 * day))
    let feed = try await RSSFeedStore(database: fixture.database).subscribe(
      feedURL: URL(string: "https://example.com/feed.xml")!, title: "Show", author: nil, synopsis: nil,
      artworkURL: nil, subscribedAt: baseline.addingTimeInterval(-400 * day))
    _ = try await RSSEpisodeStore(database: fixture.database).applyRefresh(
      feedId: feed,
      episodes: [
        RSSEpisodeUpsert(
          identityKey: "rss", enclosureURL: URL(string: "https://example.com/rss.mp3")!,
          publishedAt: baseline.addingTimeInterval(day))
      ])
    try await RSSFeedStore(database: fixture.database).applyChannelMetadata(
      feedId: feed, title: "Show", author: nil, synopsis: nil, language: nil, artworkURL: nil,
      refreshedAt: baseline)

    let both = CombinedPodcastShowActivityReading(database: fixture.database, accountId: fixture.accountID)
    let result = try #require(await first(both.observeRecentUnplayedEpisodes(in: window(5))))
    #expect(result.counts == ["show-a": 1, "rss:\(feed)": 1])
    #expect(result.nextBoundary == baseline.addingTimeInterval(31 * day))

    let followedOnly = CombinedPodcastShowActivityReading(database: fixture.database, accountId: nil)
    let rssOnly = try #require(await first(followedOnly.observeRecentUnplayedEpisodes(in: window(5))))
    #expect(rssOnly.counts == ["rss:\(feed)": 1])
  }

  @Test("the recent read ranges over the per-show publication index")
  func theRecentReadUsesThePublicationIndex() async throws {
    let fixture = try await Fixture()
    let plan = try await fixture.database.readAsync { db in
      try Row.fetchAll(
        db, sql: "EXPLAIN QUERY PLAN " + ServerPodcastShowActivityReading.recentUnplayedSQL,
        arguments: ServerPodcastShowActivityReading.recentUnplayedArguments(
          accountId: fixture.accountID, window: window(3))
      ).map { $0["detail"] as String }
    }
    let episodeStep = try #require(plan.first { $0.hasPrefix("SEARCH e ") })
    #expect(episodeStep.contains("index_podcastEpisode_browse"), "\(plan)")
    #expect(episodeStep.contains("publishedAt>"), "\(plan)")
  }

  // MARK: - Fixtures

  /// `days` after the baseline.
  private func window(_ days: Double) -> RecentEpisodeWindow {
    RecentEpisodeWindow(baseline: baseline, now: baseline.addingTimeInterval(days * day))
  }

  private func first<T: Sendable>(_ stream: AsyncStream<T>) async -> T? {
    for await value in stream { return value }
    return nil
  }
}

private struct Fixture {
  let database: AppDatabase
  let accountID: Int64
  let otherAccountID: Int64
  let libraryID: Int64
  let otherLibraryID: Int64

  init() async throws {
    let database = try AppDatabase.inMemory()
    self.database = database
    (accountID, otherAccountID, libraryID, otherLibraryID) = try await database.writeAsync { db in
      var ids: [Int64] = []
      for uuid in ["badges-a", "badges-b"] {
        var account = AccountRecord(
          clientUUID: uuid, serverBaseURL: "https://\(uuid).example.test", serverUserId: "user-\(uuid)",
          serverVersion: "2.39.0")
        try account.insert(db)
        ids.append(account.id!)
      }
      var library = LibraryRecord(
        accountId: ids[0], serverLibraryId: "podcasts", mediaType: "podcast", name: "Podcasts")
      try library.insert(db)
      var other = LibraryRecord(
        accountId: ids[1], serverLibraryId: "podcasts", mediaType: "podcast", name: "Podcasts")
      try other.insert(db)
      return (ids[0], ids[1], library.id!, other.id!)
    }
  }

  func reading() -> ServerPodcastShowActivityReading {
    ServerPodcastShowActivityReading(database: database, accountId: accountID)
  }

  func library(_ serverID: String, isIncluded: Bool) async throws -> Int64 {
    try await database.writeAsync { db in
      var library = LibraryRecord(
        accountId: accountID, serverLibraryId: serverID, mediaType: "podcast", name: serverID,
        isIncluded: isIncluded)
      try library.insert(db)
      return library.id!
    }
  }

  @discardableResult
  func show(
    _ serverID: String, library: Int64? = nil, softDeleted: Bool = false, serverEpisodeCount: Int? = nil
  ) async throws -> Int64 {
    try await insertShow(
      serverID, accountId: accountID, library: library ?? libraryID, softDeleted: softDeleted,
      serverEpisodeCount: serverEpisodeCount)
  }

  func otherAccountShow(_ serverID: String) async throws -> Int64 {
    try await insertShow(
      serverID, accountId: otherAccountID, library: otherLibraryID, softDeleted: false, serverEpisodeCount: nil)
  }

  private func insertShow(
    _ serverID: String, accountId: Int64, library: Int64, softDeleted: Bool, serverEpisodeCount: Int?
  ) async throws -> Int64 {
    try await database.writeAsync { db in
      var item = ItemRecord(
        accountId: accountId, libraryId: library, serverItemId: serverID, mediaKind: "podcast",
        title: serverID, sortTitle: serverID)
      item.softDeleted = softDeleted
      item.podcastServerEpisodeCount = serverEpisodeCount
      try item.insert(db)
      return item.id!
    }
  }

  @discardableResult
  func episode(_ serverID: String, show: Int64, publishedAt: Date?, softDeleted: Bool = false) async throws -> Int64 {
    try await database.writeAsync { db in
      let accountId = try Int64.fetchOne(db, sql: "SELECT accountId FROM item WHERE id = ?", arguments: [show])!
      var episode = PodcastEpisodeRecord(
        accountId: accountId, itemId: show, serverEpisodeId: serverID, title: serverID,
        publishedAt: publishedAt, lastSeenGeneration: 1, softDeleted: softDeleted)
      try episode.insert(db)
      return episode.id!
    }
  }

  func progress(
    show: Int64, episode: Int64, currentTime: Double, isFinished: Bool, accountId: Int64? = nil
  ) async throws {
    try await database.writeAsync { db in
      var progress = MediaProgressRecord(
        accountId: accountId ?? accountID, itemId: show, podcastEpisodeId: episode,
        currentTime: currentTime, isFinished: isFinished, serverUpdatedAt: nil, localSequence: 0,
        origin: .server, originKey: ProgressOrigin.serverOriginKey)
      try progress.insert(db)
    }
  }
}
