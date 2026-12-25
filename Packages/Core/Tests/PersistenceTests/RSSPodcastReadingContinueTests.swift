import Foundation
import GRDB
import Persistence
import Testing

/// The native show page's Continue slot reads Home's per-feed rule, narrowed to one feed.
@Suite("RSS show Continue episode", .timeLimit(.minutes(1)))
struct RSSPodcastReadingContinueTests {
  @Test
  func picksTheMostRecentlyTouchedInProgressEpisode() async throws {
    let database = try AppDatabase.inMemory()
    let feedID = try await Self.subscribe(database)
    let ids = try await Self.insertEpisodes(
      database, feedID: feedID, keys: ["older", "newer"], durations: [1_800, 1_800])
    try await Self.writeState(database, episodeID: ids["older"]!, position: 600, updatedAt: 10)
    try await Self.writeState(database, episodeID: ids["newer"]!, position: 120, updatedAt: 20)

    #expect(try await Self.continueID(database, feedID: feedID) == "newer")
  }

  /// Each exclusion is more recent than the episode that should win, so ignoring it would
  /// change the answer rather than merely lose a tie-break.
  @Test
  func skipsFinishedUnstartedHiddenAndNearlyFinishedEpisodes() async throws {
    let database = try AppDatabase.inMemory()
    let feedID = try await Self.subscribe(database)
    let ids = try await Self.insertEpisodes(
      database, feedID: feedID,
      keys: ["kept", "finished", "unstarted", "hidden", "final-minute"],
      durations: [1_800, 1_800, 1_800, 1_800, 100])
    try await Self.writeState(database, episodeID: ids["kept"]!, position: 120, updatedAt: 10)
    try await Self.writeState(
      database, episodeID: ids["finished"]!, position: 120, finished: true, updatedAt: 20)
    try await Self.writeState(database, episodeID: ids["unstarted"]!, position: 0, updatedAt: 30)
    try await Self.writeState(database, episodeID: ids["hidden"]!, position: 120, updatedAt: 40)
    _ = try await RSSEpisodeStateStore(database: database).setHiddenFromContinueListening(
      episodeId: ids["hidden"]!, isHidden: true, now: Date(timeIntervalSince1970: 45))
    try await Self.writeState(database, episodeID: ids["final-minute"]!, position: 50, updatedAt: 50)

    #expect(try await Self.continueID(database, feedID: feedID) == "kept")
  }

  @Test
  func answersNilWhenNothingIsInProgress() async throws {
    let database = try AppDatabase.inMemory()
    let feedID = try await Self.subscribe(database)
    _ = try await Self.insertEpisodes(database, feedID: feedID, keys: ["new"], durations: [1_800])

    #expect(try await Self.continueID(database, feedID: feedID) == .some(nil))
  }

  /// One rule, not two: whatever Home's Continue Listening offers for a feed, the show page
  /// offers the same episode, and another feed's progress never leaks in.
  @Test
  func agreesWithHomeForEveryFeed() async throws {
    let database = try AppDatabase.inMemory()
    let first = try await Self.subscribe(database)
    let second = try await Self.subscribe(database)
    let firstIDs = try await Self.insertEpisodes(
      database, feedID: first, keys: ["a1", "a2"], durations: [1_800, 1_800])
    let secondIDs = try await Self.insertEpisodes(
      database, feedID: second, keys: ["b1", "b2"], durations: [1_800, 1_800])
    try await Self.writeState(database, episodeID: firstIDs["a1"]!, position: 120, updatedAt: 30)
    try await Self.writeState(database, episodeID: firstIDs["a2"]!, position: 120, updatedAt: 10)
    try await Self.writeState(database, episodeID: secondIDs["b1"]!, position: 120, updatedAt: 20)
    try await Self.writeState(database, episodeID: secondIDs["b2"]!, position: 120, updatedAt: 40)

    let home = try #require(
      await Self.first(
        RSSContinueListeningReading(database: database).observeContinueListening(limit: 10)))
    for feedID in [first, second] {
      let itemID = try #require(PodcastSourceIdentity.rss(feedId: feedID)?.itemId)
      let homeEpisode = home.first { $0.serverItemId == itemID }?.episodeID
      #expect(try await Self.continueID(database, feedID: feedID) == .some(homeEpisode))
    }
  }

  /// A tick moves the ranking key on every save. Only a change of winner may reach the page.
  @Test
  func aProgressTickOnTheWinnerDoesNotReemit() async throws {
    let database = try AppDatabase.inMemory()
    let feedID = try await Self.subscribe(database)
    let ids = try await Self.insertEpisodes(
      database, feedID: feedID, keys: ["playing", "other"], durations: [1_800, 1_800])
    try await Self.writeState(database, episodeID: ids["other"]!, position: 120, updatedAt: 10)
    try await Self.writeState(database, episodeID: ids["playing"]!, position: 120, updatedAt: 20)

    let itemID = try #require(PodcastSourceIdentity.rss(feedId: feedID)?.itemId)
    var values = RSSPodcastReading(database: database)
      .observeContinueEpisodeID(itemId: itemID).makeAsyncIterator()
    #expect(await values.next() == .some("playing"))

    // A later tick of an episode with a stored state must carry a newer sequence.
    try await Self.writeState(
      database, episodeID: ids["playing"]!, position: 180, updatedAt: 30, capturedSequence: .max)
    try await Self.writeState(
      database, episodeID: ids["other"]!, position: 180, updatedAt: 40, capturedSequence: .max)
    #expect(await values.next() == .some("other"))
  }

  // MARK: - Fixtures

  private static func continueID(_ database: AppDatabase, feedID: Int64) async throws -> String?? {
    let itemID = try #require(PodcastSourceIdentity.rss(feedId: feedID)?.itemId)
    return await first(RSSPodcastReading(database: database).observeContinueEpisodeID(itemId: itemID))
  }

  private static func subscribe(_ database: AppDatabase) async throws -> Int64 {
    try await RSSFeedStore(database: database).subscribe(
      feedURL: URL(string: "https://feeds.example/\(UUID().uuidString).xml")!,
      title: "Show", author: "Host", synopsis: nil, artworkURL: nil, subscribedAt: Date())
  }

  private static func insertEpisodes(
    _ database: AppDatabase, feedID: Int64, keys: [String], durations: [Double?]
  ) async throws -> [String: Int64] {
    _ = try await RSSEpisodeStore(database: database).applyRefresh(
      feedId: feedID,
      episodes: zip(keys, durations).map { key, duration in
        RSSEpisodeUpsert(
          identityKey: key, title: key,
          enclosureURL: URL(string: "https://audio.example/\(key).mp3")!,
          durationSeconds: duration)
      })
    return try await database.readAsync { db in
      let rows = try RSSEpisodeRecord.fetchAll(
        db, sql: "SELECT * FROM rssEpisode WHERE feedId = ? ORDER BY id", arguments: [feedID])
      return try Dictionary(
        uniqueKeysWithValues: rows.map { row in (row.identityKey, try #require(row.id)) })
    }
  }

  private static func writeState(
    _ database: AppDatabase, episodeID: Int64, position: Double, finished: Bool = false,
    updatedAt: TimeInterval, capturedSequence: Int64 = 0
  ) async throws {
    _ = try await RSSEpisodeStateStore(database: database).recordTick(
      episodeId: episodeID, position: position, finished: finished,
      capturedSequence: capturedSequence, now: Date(timeIntervalSince1970: updatedAt))
  }

  private static func first<T: Sendable>(_ stream: AsyncStream<T>) async -> T? {
    for await value in stream { return value }
    return nil
  }
}
