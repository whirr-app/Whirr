import Foundation
import GRDB
import Persistence
import TestSupport
import Testing

@testable import AppModel

@MainActor @Suite(.timeLimit(.minutes(1)))
struct EpisodeArchiveModelTests {
  @Test func noticeTimesOutOnTheModelTimerAndUndoRestoresTheBatch() async throws {
    let (database, ids) = try await Self.followedShow(episodes: 3)
    let timers = ManualTimers()
    let model = EpisodeArchiveModel(
      store: EpisodeArchiveStore(database: database), sleep: { await timers.wait($0) })
    model.holdDuration = .seconds(24)

    #expect(await model.set(Set(ids.prefix(2)), archived: true))
    #expect(model.notice?.message == "2 episodes archived")
    #expect(model.notice?.canUndo == true)
    await model.undo()
    #expect(model.notice == nil)

    #expect(await model.set([ids[2]], archived: true))
    #expect(await waitUntil { await timers.durations == [.seconds(24), .seconds(24)] })
    await timers.fire(1)
    #expect(await waitUntil { model.notice == nil })
    // Expiry ends the Undo opportunity.
    await model.undo()
    #expect(try await Self.archivedCount(database) == 1)
    // The first notice's timer was cancelled by Undo; firing it late must not disturb anything.
    await timers.fire(0)
  }

  @Test func timingOutARestoreClearsItsUndoMarker() async throws {
    let (database, ids) = try await Self.followedShow(episodes: 1)
    let timers = ManualTimers()
    let model = EpisodeArchiveModel(
      store: EpisodeArchiveStore(database: database), sleep: { await timers.wait($0) })
    #expect(await model.set([ids[0]], archived: true))
    #expect(await model.set([ids[0]], archived: false))
    #expect(await waitUntil { await timers.durations.count == 2 })
    await timers.fire(1)
    // A leftover marker would keep a dropped episode from being swept until relaunch.
    #expect(
      await waitUntil {
        (try? await database.readAsync { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM rssEpisodeArchive") }) == 0
      })
    await timers.fire(0)
  }

  @Test func restoreNeverPromisesLatest() async throws {
    let (database, ids) = try await Self.followedShow(episodes: 1)
    let model = EpisodeArchiveModel(store: EpisodeArchiveStore(database: database), sleep: { _ in })
    #expect(await model.set([ids[0]], archived: true))
    #expect(await model.set([ids[0]], archived: false))
    #expect(model.notice?.message == "1 episode restored to its show")
  }

  @Test func archiveRemovesOnlyNewlyArchivedDownloadsUsingCanonicalKeys() async throws {
    let (database, ids) = try await Self.followedShow(episodes: 3)
    let store = EpisodeArchiveStore(database: database)
    _ = try await store.set([ids[1]], archived: true)
    try await database.writeAsync { db in
      try db.execute(sql: "UPDATE rssEpisode SET alternateIdentityKey = 'old' WHERE identityKey = 'e0'")
      for row in try Int64.fetchAll(db, sql: "SELECT id FROM rssEpisode WHERE identityKey != 'e2'") {
        var download = RSSDownloadRecord(
          episodeId: row, state: .completed, relativePath: "episode-\(row)",
          decidedStamp: Date(), createdAt: Date(), updatedAt: Date())
        try download.insert(db)
      }
    }
    var removed: [ListeningIdentity] = []
    let model = EpisodeArchiveModel(store: store, removeDownload: { removed.append($0) })
    let alias = try #require(ListeningIdentity.resolving(itemID: ids[0].itemID, episodeID: "old"))
    #expect(await model.set([alias, ids[1], ids[2]], archived: true))
    #expect(removed == [ids[0]])
    #expect(await model.set(Set(ids), archived: false))
    #expect(removed == [ids[0]])
  }

  private static func followedShow(episodes: Int) async throws -> (AppDatabase, [ListeningIdentity]) {
    let database = try AppDatabase.inMemory()
    let feed = try await RSSFeedStore(database: database).subscribe(
      feedURL: URL(string: "https://example.org/model")!, title: "Model", author: nil,
      synopsis: nil, artworkURL: nil, subscribedAt: Date())
    try await database.writeAsync { db in
      for index in 0..<episodes {
        var row = RSSEpisodeRecord(
          feedId: feed, identityKey: "e\(index)", title: "E\(index)",
          enclosureURL: "https://example.org/\(index).mp3", lastSeenGeneration: 0)
        try row.insert(db)
      }
    }
    let ids = (0..<episodes).compactMap { ListeningIdentity.rssEpisode(feedID: feed, episodeID: "e\($0)") }
    return (database, ids)
  }

  private static func archivedCount(_ database: AppDatabase) async throws -> Int {
    try await database.readAsync {
      try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM rssEpisodeArchive WHERE archivedAt IS NOT NULL") ?? 0
    }
  }
}

/// Timers that end only when the test fires them, so expiry is driven, not waited for.
private actor ManualTimers {
  private(set) var durations: [Duration] = []
  private var waiters: [Int: CheckedContinuation<Void, Never>] = [:]

  func wait(_ duration: Duration) async {
    let index = durations.count
    durations.append(duration)
    await withCheckedContinuation { waiters[index] = $0 }
  }

  func fire(_ index: Int) {
    waiters.removeValue(forKey: index)?.resume()
  }
}
