import Foundation
import GRDB
import Persistence
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

/// The show screen's selected reset, through the production ABS graph down to the outbox. A reset
/// must reach other devices as a deleted server row (ADR 0011); a position-zero PATCH reaches them
/// as a Resolution Center conflict instead.
@MainActor
struct PodcastShowSelectedResetTests {
  @Test func selectedResetQueuesARowDeletingResetForEveryServerEpisode() async throws {
    let fixture = try await ServerShowFixture()
    let playback = PlaybackModelHarness().model
    let intents = PlaybackPodcastEpisodeIntents(
      playback: playback, queue: FakeListeningQueueStoring(), downloadIntents: FakeDownloadIntents(),
      progress: ABSEpisodeProgressBackend(
        progressIntents: try ItemProgressCoordinator(database: fixture.database)),
      savedShelf: FakeSavedShelfStoring())
    let reading = PodcastShowFixtureReading()
    let show = PodcastShowModel(
      itemID: ServerShowFixture.showID, reading: reading, episodeIntents: intents)
    reading.push(
      [
        PodcastShowModelTests.episode(id: "ep-1", isFinished: true),
        PodcastShowModelTests.episode(id: "ep-2", isPlayed: true),
      ], itemID: ServerShowFixture.showID)
    await waitUntil { show.episodes.count == 2 }

    let succeeded = await show.performSelectedAction(.resetProgress, episodeIDs: ["ep-1", "ep-2"])

    #expect(succeeded == ["ep-1", "ep-2"])
    let operations = try await fixture.outboxOperations()
    #expect(operations.count == 2)
    for operation in operations {
      #expect(operation.operationKind == OutboxOperationKind.progressReset.rawValue)
      #expect(operation.progressResetMedium == .audio)
    }
    #expect(
      Set(operations.compactMap(\.podcastEpisodeId))
        == Set(fixture.episodeRowIDs.values))
  }
}

/// One signed-in account with one server podcast and two episodes, as the sync engine stores them.
private struct ServerShowFixture {
  static let showID = "show-1"
  static let episodeIDs = ["ep-1", "ep-2"]

  let database: AppDatabase
  let episodeRowIDs: [String: Int64]

  init() async throws {
    let database = try AppDatabase.inMemory()
    self.database = database
    episodeRowIDs = try await database.writeAsync { db in
      var account = AccountRecord(
        clientUUID: "device-origin", serverBaseURL: "https://example.test",
        serverUserId: "user", serverVersion: "2.26.0")
      try account.insert(db)
      let accountID = try #require(account.id)
      var library = LibraryRecord(
        accountId: accountID, serverLibraryId: "library-1", mediaType: "podcast",
        name: "Podcasts")
      try library.insert(db)
      var show = ItemRecord(
        accountId: accountID, libraryId: try #require(library.id), serverItemId: Self.showID,
        mediaKind: "podcast", title: "A Show", sortTitle: "a show")
      try show.insert(db)
      let showRowID = try #require(show.id)
      var rowIDs: [String: Int64] = [:]
      for episodeID in Self.episodeIDs {
        var episode = PodcastEpisodeRecord(
          accountId: accountID, itemId: showRowID, serverEpisodeId: episodeID,
          title: episodeID, lastSeenGeneration: 1)
        try episode.insert(db)
        let rowID: Int64 = try #require(episode.id)
        rowIDs[episodeID] = rowID
      }
      return rowIDs
    }
  }

  func outboxOperations() async throws -> [OutboxOperationRecord] {
    try await database.readAsync { db in
      try OutboxOperationRecord.order(Column("id")).fetchAll(db)
    }
  }
}
