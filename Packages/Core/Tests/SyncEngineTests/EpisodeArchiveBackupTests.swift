import Foundation
import GRDB
import Persistence
import SyncEngine
import Testing

@Suite struct EpisodeArchiveBackupTests {
  @Test func archiveOnlyBackupIsAdditive() async throws {
    let source = try AppDatabase.inMemory()
    let feed = try await RSSFeedStore(database: source).subscribe(
      feedURL: URL(string: "https://example.org/feed.xml")!, title: "Library", author: nil,
      synopsis: nil, artworkURL: nil, subscribedAt: Date())
    try await source.writeAsync { db in
      var row = RSSEpisodeRecord(
        feedId: feed, identityKey: "test", title: "Archived",
        enclosureURL: "https://example.org/test.mp3", publishedAt: Date(),
        durationSeconds: 300, lastSeenGeneration: 0)
      try row.insert(db)
    }
    let id = try #require(ListeningIdentity.rssEpisode(feedID: feed, episodeID: "test"))
    let change = try await EpisodeArchiveStore(database: source).set([id], archived: true)
    #expect(change.count == 1)
    let contents = try await NativePodcastBackupReader(database: source).contents()
    let snapshot = try PodcastBackupSnapshotMapping.snapshot(from: contents, exportedAt: Date()).snapshot
    let data = try PodcastStateSnapshotCodec.encodeWrapped(snapshot)
    let decoded = try PodcastStateSnapshotCodec.decodeWrapped(data)
    let imported = PodcastBackupSnapshotMapping.contents(from: decoded)
    let episode = try #require(imported.episodes.first)
    #expect(episode.archivedAt != nil)
    #expect(episode.state == nil)
    #expect(episode.savedAt == nil)
    let destination = try AppDatabase.inMemory()
    let restorer = NativePodcastBackupRestorer(database: destination)
    #expect(try await restorer.preview(imported).archivesAdded == 1)
    #expect(try await restorer.restore(imported).archivesAdded == 1)
    #expect(try await restorer.restore(imported).archivesAdded == 0)
    var old = imported
    old.episodes[0].archivedAt = nil
    _ = try await restorer.restore(old)
    var archives = EpisodeArchiveStore(database: destination).observe().makeAsyncIterator()
    #expect(await archives.next()?.first?.title == "Archived")
  }
}
