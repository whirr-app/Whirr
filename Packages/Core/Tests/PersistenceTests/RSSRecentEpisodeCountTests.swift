import Foundation
import GRDB
import TestSupport
import Testing

@testable import Persistence

/// The episode-badge count: unstarted current releases published inside the 30-day window that
/// begins no earlier than the device baseline or the feed's follow date.
@Suite(.timeLimit(.minutes(1))) struct RSSRecentEpisodeCountTests {
  private let day: TimeInterval = 24 * 60 * 60
  private let baseline = Date(timeIntervalSince1970: 1_800_000_000)

  @Test("an upgrade with a large backlog starts clean and counts only later releases")
  func anUpgradeStartsClean() async throws {
    let database = try AppDatabase.inMemory()
    let feed = try await subscribe(database, at: baseline.addingTimeInterval(-400 * day))
    let backlog = (0..<843).map { episode("old\($0)", baseline.addingTimeInterval(-Double($0 + 1) * 60)) }
    let releases = [
      episode("new1", baseline.addingTimeInterval(day)), episode("new2", baseline.addingTimeInterval(2 * day)),
    ]
    try await refresh(database, feed: feed, episodes: backlog + releases)

    let now = baseline.addingTimeInterval(3 * day)
    let result = try #require(await first(reading(database).observeRecentUnplayedEpisodes(in: window(now))))
    #expect(result.counts == ["rss:\(feed)": 2])
    #expect(result.nextBoundary == baseline.addingTimeInterval(31 * day))
  }

  @Test("the lower bound is exclusive and the upper bound inclusive")
  func boundaryEquality() async throws {
    let database = try AppDatabase.inMemory()
    let feed = try await subscribe(database, at: baseline.addingTimeInterval(-day))
    let now = baseline.addingTimeInterval(40 * day)
    let lower = now.addingTimeInterval(-RecentEpisodeWindow.length)
    try await refresh(
      database, feed: feed,
      episodes: [
        episode("atLower", lower), episode("justInside", lower.addingTimeInterval(1)),
        episode("atNow", now), episode("future", now.addingTimeInterval(1)), episode("undated", nil),
      ])
    let result = try #require(await first(reading(database).observeRecentUnplayedEpisodes(in: window(now))))
    #expect(result.counts == ["rss:\(feed)": 2])
    // The future release arrives before the oldest counted one ages out.
    #expect(result.nextBoundary == now.addingTimeInterval(1))

    let atBaseline = try await RSSRecentEpisodeCountTests.countAt(
      database, feed: feed, window: RecentEpisodeWindow(baseline: lower, now: now))
    #expect(atBaseline == 2)
  }

  @Test("a late follow counts only releases after the follow date")
  func lateFollowUsesSubscribedAt() async throws {
    let database = try AppDatabase.inMemory()
    let followed = baseline.addingTimeInterval(10 * day)
    let feed = try await subscribe(database, at: followed)
    try await refresh(
      database, feed: feed,
      episodes: [
        episode("before", followed.addingTimeInterval(-day)), episode("atFollow", followed),
        episode("after", followed.addingTimeInterval(day)),
      ])
    let now = followed.addingTimeInterval(2 * day)
    #expect(try await Self.countAt(database, feed: feed, window: window(now)) == 1)
  }

  @Test("a restored feed with an old follow date is still bounded by the device baseline (B9)")
  func restoredFeedIsBoundedByTheBaseline() async throws {
    let database = try AppDatabase.inMemory()
    let feed = try await subscribe(database, at: baseline.addingTimeInterval(-900 * day))
    let now = baseline.addingTimeInterval(10 * day)
    try await refresh(
      database, feed: feed,
      episodes: [
        episode("beforeBaseline", baseline.addingTimeInterval(-day)), episode("atBaseline", baseline),
        episode("afterBaseline", baseline.addingTimeInterval(day)),
      ])
    // Both older episodes sit inside the 30-day window and after the original follow date.
    #expect(try await Self.countAt(database, feed: feed, window: window(now)) == 1)
  }

  @Test("releases older than 30 days age out")
  func releasesAgeOut() async throws {
    let database = try AppDatabase.inMemory()
    let feed = try await subscribe(database, at: baseline)
    let now = baseline.addingTimeInterval(60 * day)
    try await refresh(
      database, feed: feed,
      episodes: [
        episode("aged", now.addingTimeInterval(-31 * day)), episode("recent1", now.addingTimeInterval(-29 * day)),
        episode("recent2", now.addingTimeInterval(-day)),
      ])
    let result = try #require(await first(reading(database).observeRecentUnplayedEpisodes(in: window(now))))
    #expect(result.counts == ["rss:\(feed)": 2])
    #expect(result.nextBoundary == now.addingTimeInterval(day))
  }

  @Test("starting, finishing and archiving remove an episode; resetting restores it")
  func playbackAndArchiveChangeTheCount() async throws {
    let database = try AppDatabase.inMemory()
    let feed = try await subscribe(database, at: baseline)
    try await refresh(
      database, feed: feed,
      episodes: (1...3).map { episode("e\($0)", baseline.addingTimeInterval(Double($0) * day)) })
    let now = baseline.addingTimeInterval(5 * day)
    var stream = reading(database).observeRecentUnplayedEpisodes(in: window(now)).makeAsyncIterator()
    #expect(await stream.next()?.counts["rss:\(feed)"] == 3)

    let states = RSSEpisodeStateStore(database: database)
    let first = try #require(try await id(database, feed: feed, key: "e1"))
    _ = try await states.recordTick(episodeId: first, position: 0.5, finished: false, capturedSequence: 0, now: now)
    #expect(await stream.next()?.counts["rss:\(feed)"] == 2)
    let second = try #require(try await id(database, feed: feed, key: "e2"))
    _ = try await states.setFinished(episodeId: second, finished: true, now: now)
    #expect(await stream.next()?.counts["rss:\(feed)"] == 1)
    let third = try #require(try await id(database, feed: feed, key: "e3"))
    try await database.writeAsync { db in
      try db.execute(
        sql: "INSERT INTO rssEpisodeArchive(episodeId, archivedAt, revision) VALUES (?, ?, 'test')",
        arguments: [third, now])
    }
    #expect(await stream.next()?.counts["rss:\(feed)"] == 0)
    _ = try await states.setFinished(episodeId: second, finished: false, now: now)
    #expect(await stream.next()?.counts["rss:\(feed)"] == 1)
  }

  @Test("a refresh in progress or a failed refresh keeps the local count (B7)")
  func unconfirmedRefreshKeepsTheCount() async throws {
    let database = try AppDatabase.inMemory()
    let feed = try await subscribe(database, at: baseline)
    try await refresh(database, feed: feed, episodes: [episode("e1", baseline.addingTimeInterval(day))])
    let now = baseline.addingTimeInterval(2 * day)
    try await RSSFeedStore(database: database).recordRefreshAttempt(feedID: feed, at: now)
    #expect(try await Self.countAt(database, feed: feed, window: window(now)) == 1)
  }

  @Test("a feed that never refreshed successfully is unavailable, not zero")
  func neverRefreshedIsUnavailable() async throws {
    let database = try AppDatabase.inMemory()
    let empty = try await subscribe(database, at: baseline)
    let pending = try await subscribe(database, at: baseline)
    _ = try await RSSEpisodeStore(database: database).applyRefresh(
      feedId: pending, episodes: [episode("e1", baseline.addingTimeInterval(day))])
    try await RSSFeedStore(database: database).recordRefreshAttempt(feedID: pending, at: baseline)
    let refreshed = try await subscribe(database, at: baseline)
    try await refresh(database, feed: refreshed, episodes: [])

    let result = try #require(
      await first(reading(database).observeRecentUnplayedEpisodes(in: window(baseline.addingTimeInterval(2 * day)))))
    #expect(result.counts == ["rss:\(refreshed)": 0])
    #expect(result.counts["rss:\(empty)"] == nil)
    #expect(result.nextBoundary == nil)
  }

  @Test("episodes the publisher no longer lists are not counted")
  func staleGenerationsAreIgnored() async throws {
    let database = try AppDatabase.inMemory()
    let feed = try await subscribe(database, at: baseline)
    let episodes = [
      episode("kept", baseline.addingTimeInterval(day)), episode("dropped", baseline.addingTimeInterval(day)),
    ]
    try await refresh(database, feed: feed, episodes: episodes)
    try await refresh(database, feed: feed, episodes: [episodes[0]])
    #expect(try await Self.countAt(database, feed: feed, window: window(baseline.addingTimeInterval(2 * day))) == 1)
  }

  @Test("adding the recent count leaves the full library activity unchanged")
  func fullActivityIsUnchanged() async throws {
    let database = try AppDatabase.inMemory()
    let feed = try await subscribe(database, at: baseline)
    try await refresh(
      database, feed: feed,
      episodes: [episode("old", baseline.addingTimeInterval(-day)), episode("new", baseline.addingTimeInterval(day))])
    let activity = try #require(await first(reading(database).observeLibraryActivity()))
    #expect(activity["rss:\(feed)"] == .known(unplayed: 2, inProgress: 0))
  }

  @Test("the recent read ranges over the per-feed publication index")
  func theRecentReadUsesThePublicationIndex() async throws {
    let database = try AppDatabase.inMemory()
    let plan = try await database.readAsync { db in
      try Row.fetchAll(
        db, sql: "EXPLAIN QUERY PLAN " + RSSPodcastReading.recentUnplayedSQL,
        arguments: RSSPodcastReading.recentUnplayedArguments(window(baseline))
      ).map { $0["detail"] as String }
    }
    let episodeStep = try #require(plan.first { $0.hasPrefix("SEARCH e ") })
    #expect(episodeStep.contains("index_rssEpisode_on_feed_publishedAt"), "\(plan)")
    #expect(episodeStep.contains("publishedAt>"), "\(plan)")
  }

  // MARK: - Fixtures

  private func window(_ now: Date) -> RecentEpisodeWindow {
    RecentEpisodeWindow(baseline: baseline, now: now)
  }

  private func reading(_ database: AppDatabase) -> RSSPodcastReading {
    RSSPodcastReading(database: database)
  }

  private func episode(_ key: String, _ publishedAt: Date?) -> RSSEpisodeUpsert {
    RSSEpisodeUpsert(
      identityKey: key, enclosureURL: URL(string: "https://example.com/\(key).mp3")!, publishedAt: publishedAt)
  }

  private func subscribe(_ database: AppDatabase, at subscribedAt: Date) async throws -> Int64 {
    try await RSSFeedStore(database: database).subscribe(
      feedURL: URL(string: "https://example.com/\(UUID().uuidString).xml")!, title: "Show", author: nil,
      synopsis: nil, artworkURL: nil, subscribedAt: subscribedAt)
  }

  /// A successful refresh: the episodes become the current generation and the feed is confirmed.
  private func refresh(_ database: AppDatabase, feed: Int64, episodes: [RSSEpisodeUpsert]) async throws {
    _ = try await RSSEpisodeStore(database: database).applyRefresh(feedId: feed, episodes: episodes)
    try await RSSFeedStore(database: database).applyChannelMetadata(
      feedId: feed, title: "Show", author: nil, synopsis: nil, language: nil, artworkURL: nil,
      refreshedAt: baseline.addingTimeInterval(-2 * day))
  }

  private func id(_ database: AppDatabase, feed: Int64, key: String) async throws -> Int64? {
    try await database.readAsync { db in
      try Int64.fetchOne(
        db, sql: "SELECT id FROM rssEpisode WHERE feedId = ? AND identityKey = ?", arguments: [feed, key])
    }
  }

  private static func countAt(_ database: AppDatabase, feed: Int64, window: RecentEpisodeWindow) async throws -> Int? {
    let stream = RSSPodcastReading(database: database).observeRecentUnplayedEpisodes(in: window)
    for await value in stream { return value.counts["rss:\(feed)"] }
    return nil
  }

  private func first<T: Sendable>(_ stream: AsyncStream<T>) async -> T? {
    for await value in stream { return value }
    return nil
  }
}
