import Foundation
import GRDB
import Synchronization
import Testing

@testable import Persistence

// MARK: - Change triggers

/// Playback saves its position every 15 s and a transfer its byte count four times a second. Each
/// of those write paths runs here through its production store; neither may reach the index.
extension SpotlightLibraryReaderTests {
  private struct Fixture {
    let seed: ReadingSeed
    let book: Int64
    let show: Int64
    let episode: Int64
    let download: Int64
    let rssEpisode: Int64
    let rssDownload: Int64
    let sessions: PlaybackSessionStore
    let downloads: DownloadStore
    let rssDownloads: RSSDownloadStore
    let rssStates: RSSEpisodeStateStore

    static func make() async throws -> Fixture {
      let seed = try await ReadingSeed.make()
      // Constructing a transfer store recovers `downloading` rows as interrupted: build them first.
      let downloads = try DownloadStore(database: seed.database)
      let rssDownloads = try RSSDownloadStore(database: seed.database)
      let book = try seed.item("book")
      let show = try seed.item("show", .podcast)
      let episode = try await seed.episode(of: show, "ep", title: "Episode")
      try await seed.progress(
        book, currentTime: 10, isFinished: false, lastActivityAt: Date(timeIntervalSince1970: 2_000))
      try await seed.download(show, episode: episode, state: .downloading)
      let database = seed.database
      let feed = try await RSSFeedStore(database: database).subscribe(
        feedURL: #require(URL(string: "https://example.org/show")), title: "Feed", author: nil,
        synopsis: nil, artworkURL: nil, subscribedAt: Date())
      let ids = try await database.writeAsync { db -> (Int64, Int64) in
        var record = RSSEpisodeRecord(
          feedId: feed, identityKey: "key", title: "Native", enclosureURL: "https://example.org/a",
          lastSeenGeneration: 0)
        try record.insert(db)
        let episode = try #require(record.id)
        try db.execute(
          sql: """
            INSERT INTO rssDownload
              (episodeId, state, relativePath, expectedBytes, actualBytes, origin, decidedStamp, createdAt, updatedAt)
            VALUES (?, 'downloading', 'e.mp3', 0, 0, 'manual', ?, ?, ?)
            """, arguments: [episode, Date(), Date(), Date()])
        return (episode, db.lastInsertedRowID)
      }
      let rssStates = RSSEpisodeStateStore(database: database)
      _ = try await rssStates.recordTick(
        episodeId: ids.0, position: 5, finished: false, capturedSequence: 0,
        now: Date(timeIntervalSince1970: 1_000))
      let downloadID = try await database.readAsync { db in
        try #require(try Int64.fetchOne(db, sql: "SELECT id FROM download"))
      }
      return Fixture(
        seed: seed, book: book, show: show, episode: episode, download: downloadID,
        rssEpisode: ids.0, rssDownload: ids.1,
        sessions: PlaybackSessionStore(database: database, outbox: try OutboxStore(database: database)),
        downloads: downloads, rssDownloads: rssDownloads,
        rssStates: rssStates)
    }

    /// Ten ticks of every hot write: session and sessionless position saves on the most recent
    /// item, both transfers.
    func playAndTransfer() async throws {
      let session = try sessions.startSession(
        accountId: seed.accountId, clientSessionId: "session", itemId: book,
        startedAt: Date(timeIntervalSince1970: 3_000))
      for tick in 1...10 {
        func position(_ sequence: Int) -> PlaybackTick {
          PlaybackTick(
            globalPosition: Double(10 + sequence), isFinished: false, deltaSecondsSinceLastTick: 15,
            localSequence: Int64(sequence), originKey: "client", segmentKey: "segment",
            now: Date(timeIntervalSince1970: Double(3_000 + sequence)))
        }
        _ = try sessions.recordTick(sessionId: try #require(session.id), tick: position(2 * tick - 1))
        _ = try sessions.recordSessionlessTick(
          accountId: seed.accountId, itemId: book, podcastEpisodeId: nil, serverItemId: "book", tick: position(2 * tick)
        )
        _ = try await rssStates.recordTick(
          episodeId: rssEpisode, position: Double(5 + tick), finished: false, capturedSequence: .max,
          now: Date(timeIntervalSince1970: Double(1_000 + tick)))
        _ = try downloads.updateProgress(downloadId: download, receivedBytes: Int64(tick))
        _ = try rssDownloads.updateProgress(downloadId: rssDownload, actualBytes: Int64(tick), expectedBytes: 100)
      }
    }

    func summary() async throws -> SpotlightLibraryReader.ProgressSummary {
      let account = seed.accountId
      return try await seed.database.readAsync { try SpotlightLibraryReader.progressSummary($0, accountID: account) }
    }
  }

  /// Counts the transactions that touch the index's structural region, synchronously at commit.
  private final class RegionProbe: Sendable {
    private final class Counter: Sendable {
      let value = Mutex(0)
    }
    private let counter = Counter()
    let cancellable: AnyDatabaseCancellable

    init(_ database: AppDatabase, accountID: Int64?) {
      let counter = counter
      cancellable = DatabaseRegionObservation(tracking: SpotlightLibraryReader.structureRegion(accountID: accountID))
        .start(in: database.dbWriter, onError: { _ in }, onChange: { _ in counter.value.withLock { $0 += 1 } })
    }

    var changes: Int { counter.value.withLock { $0 } }
  }

  @Test func playbackPositionsAndByteProgressNeverSignal() async throws {
    let fixture = try await Fixture.make()
    let probe = RegionProbe(fixture.seed.database, accountID: fixture.seed.accountId)
    let before = try await fixture.summary()
    try await fixture.playAndTransfer()
    #expect(probe.changes == 0)
    #expect(try await fixture.summary() == before)

    // Sentinels: each change the index needs is seen exactly once.
    _ = try fixture.downloads.complete(downloadId: fixture.download, finalSizeBytes: 100)
    #expect(probe.changes == 1)
    _ = try fixture.rssDownloads.complete(downloadId: fixture.rssDownload, actualBytes: 100)
    #expect(probe.changes == 2)
    _ = try await fixture.seed.episode(of: fixture.show, "new", title: "New")
    #expect(probe.changes == 3)
    _ = probe.cancellable
  }

  /// A server podcast refresh re-sends every episode and stamps each with a new generation. When
  /// nothing an index entry shows has changed, the index must not hear of it.
  @Test func aPodcastRefreshThatChangesNothingShownNeverSignals() async throws {
    let fixture = try await Fixture.make()
    let database = fixture.seed.database
    let sent = try await database.readAsync { db in
      try #require(try PodcastEpisodeRecord.fetchOne(db, key: fixture.episode))
    }
    let store = PodcastRefreshStore(database: database)
    func refresh(_ episode: PodcastEpisodeRecord) throws {
      var episode = episode
      episode.id = nil
      try store.apply(
        PodcastRefreshApplication(
          accountId: fixture.seed.accountId, itemId: fixture.show, episodes: [episode], responseIsComplete: true)
      ) { _ in .applyServer }
    }
    let probe = RegionProbe(database, accountID: fixture.seed.accountId)

    try refresh(sent)
    try refresh(sent)
    #expect(probe.changes == 0)

    var renamed = sent
    renamed.title = "Renamed"
    try refresh(renamed)
    #expect(probe.changes == 1)
    _ = probe.cancellable
  }

  @Test func progressSummaryFollowsMembershipAndRecency() async throws {
    let fixture = try await Fixture.make()
    let first = try await fixture.summary()
    #expect(first.inProgress.count == 2)
    #expect(first.recent.count == 2)

    // Starting an episode joins the set.
    try await fixture.seed.progress(
      fixture.show, episode: fixture.episode, currentTime: 3, isFinished: false,
      lastActivityAt: Date(timeIntervalSince1970: 500))
    let started = try await fixture.summary()
    #expect(started.inProgress.count == 3)
    #expect(started.recent.last == started.inProgress.subtracting(first.inProgress).first)

    // Playing an older item moves it to the front without changing membership.
    _ = try await fixture.rssStates.recordTick(
      episodeId: fixture.rssEpisode, position: 9, finished: false, capturedSequence: .max,
      now: Date(timeIntervalSince1970: 9_000))
    let reordered = try await fixture.summary()
    #expect(reordered.inProgress == started.inProgress)
    #expect(reordered.recent.first == "r\(fixture.rssEpisode)")

    // Finishing leaves it.
    _ = try await fixture.rssStates.recordTick(
      episodeId: fixture.rssEpisode, position: 9, finished: true, capturedSequence: .max,
      now: Date(timeIntervalSince1970: 9_001))
    #expect(try await fixture.summary().inProgress.count == 2)
  }

  @Test func changesEmitOneBaselineThenEachIndexedChange() async throws {
    let fixture = try await Fixture.make()
    let reader = SpotlightLibraryReader(database: fixture.seed.database, digester: Probe())
    var updates = reader.changes(accountID: fixture.seed.accountId).makeAsyncIterator()
    _ = await updates.next()
    try await fixture.seed.progress(
      fixture.show, episode: fixture.episode, currentTime: 3, isFinished: false,
      lastActivityAt: Date(timeIntervalSince1970: 500))
    #expect(await updates.next() == [.personal])
    _ = try fixture.downloads.complete(downloadId: fixture.download, finalSizeBytes: 100)
    #expect(await updates.next() == [.personal])
  }
}

extension SpotlightLibraryReaderTests {
  @Test func changingBooksOnlyUpdatesSuggestions() async throws {
    let fixture = try await Fixture.make()
    let account = fixture.seed.accountId
    let second = try fixture.seed.item("another")
    let reader = SpotlightLibraryReader(database: fixture.seed.database, digester: Probe())
    var changes = reader.changes(accountID: account).makeAsyncIterator()
    #expect(await changes.next() == [.full])
    try await fixture.seed.progress(
      second, currentTime: 3, isFinished: false, lastActivityAt: Date(timeIntervalSince1970: 4000))
    #expect(await changes.next() == [.suggestions])
    let recent = try await reader.recentPlayables(accountID: account)
    #expect(recent.prefix(2).map(\.itemID) == ["another", "book"])
    #expect(recent.last?.episodeID == "key")
    let podcastOnly = try await reader.recentPlayables(accountID: nil)
    #expect(podcastOnly.map(\.episodeID) == ["key"])
    let personal = try await reader.indexEntries(accountID: account, changes: [.personal])
    #expect(personal.count == 2)
    #expect(personal.allSatisfy { $0.kind == .episode })
  }

  @Test func onlyCompletedPullAndStandaloneChangesSelectTheAffectedLibrary() async throws {
    let seed = try await ReadingSeed.make()
    let other = try await seed.library("other")
    try seed.item("book")
    try seed.item("second", in: other)
    let reader = SpotlightLibraryReader(database: seed.database, digester: Probe())
    var stream = reader.changes(accountID: seed.accountId).makeAsyncIterator()
    #expect(await stream.next() == [.full])
    let runs = SyncRunDAO(database: seed.database)
    let run = try runs.startRun(
      accountId: seed.accountId, libraryId: other, reason: "test", generation: 1, sortRequested: nil, startedAt: Date())
    try await seed.database.writeAsync { db in
      try db.execute(sql: "UPDATE item SET title='Updated' WHERE serverItemId='second'")
    }
    try runs.finish(runId: try #require(run.id), state: .completed, completedAt: Date(), errorCategory: nil)
    #expect(await stream.next() == [.catalogue("other")])
    try seed.item("third")
    #expect(await stream.next() == [.catalogue("lib1")])
    let rows = try await reader.indexEntries(accountID: seed.accountId, changes: [.catalogue("other")])
    #expect(rows.map(\.title) == ["Updated"])
    let personal = try await reader.indexEntries(accountID: seed.accountId, changes: [.personal])
    #expect(personal.isEmpty)
    try await seed.database.writeAsync { db in
      try db.execute(sql: "UPDATE library SET isIncluded=0 WHERE serverLibraryId='other'")
    }
    #expect(await stream.next() == [.catalogue("other")])
    #expect(try await reader.indexEntries(accountID: seed.accountId, changes: [.catalogue("other")]).isEmpty)
  }

  /// Metadata backfill, search results and detail loads rewrite books outside a pull. Only a
  /// change to what Spotlight shows may signal; a backfill batch repeats most fields unchanged.
  @Test func standaloneWritesSignalOnlyIndexedChanges() async throws {
    let seed = try await ReadingSeed.make()
    let other = try await seed.library("other")
    try seed.item("book", seriesName: "Saga")
    try seed.item("second", in: other)
    let reader = SpotlightLibraryReader(database: seed.database, digester: Probe())
    var stream = reader.changes(accountID: seed.accountId).makeAsyncIterator()
    #expect(await stream.next() == [.full])
    let batch = ExpandedMetadataBatchStore(database: seed.database)
    func expanded(series: String) -> ExpandedItemMetadataMutation {
      ExpandedItemMetadataMutation(
        serverItemId: "book", seriesName: series, narratorName: nil, itemDescription: "Blurb",
        ebookFileIno: nil, ebookFileExt: nil, chapters: [])
    }
    try seed.item("book", seriesName: "Saga")
    try await batch.store([expanded(series: "Saga")], accountId: seed.accountId, fetchedAt: Date())
    // Had either unchanged write signalled, its library would arrive before this one.
    try seed.item("second", title: "Renamed", in: other)
    #expect(await stream.next() == [.catalogue("other")])
    try await batch.store([expanded(series: "Saga II")], accountId: seed.accountId, fetchedAt: Date())
    #expect(await stream.next() == [.catalogue("lib1")])
  }

  /// Every foreground refreshes each feed. A refresh that changes nothing Spotlight shows must not
  /// reach the index, though it stamps validators, attempt and refresh times and the generation.
  /// An episode leaving or rejoining its feed changes the native continue winner, which reads the
  /// generation columns the region does not observe, so the refresh notifies it explicitly.
  @Test func unchangedFeedRefreshNeverSignals() async throws {
    let seed = try await ReadingSeed.make()
    let database = seed.database
    let feeds = RSSFeedStore(database: database)
    let episodes = RSSEpisodeStore(database: database)
    let url = try #require(URL(string: "https://example.org/feed"))
    let enclosure = try #require(URL(string: "https://example.org/1.mp3"))
    let feed = try await feeds.subscribe(
      feedURL: url, title: "Feed", author: nil, synopsis: nil, artworkURL: nil, subscribedAt: Date())
    func refresh(_ title: String?) async throws {
      try await feeds.recordRefreshAttempt(feedID: feed, at: Date())
      try await feeds.storeValidators(etag: UUID().uuidString, lastModified: nil, feedURL: url)
      try await feeds.applyChannelMetadata(
        feedId: feed, title: "Feed", author: "Host", synopsis: "About", language: "en", artworkURL: nil,
        refreshedAt: Date())
      _ = try await episodes.applyRefresh(
        feedId: feed,
        episodes: title.map {
          [
            RSSEpisodeUpsert(
              identityKey: "one", title: $0, enclosureURL: enclosure,
              publishedAt: Date(timeIntervalSince1970: 1), durationSeconds: 60)
          ]
        } ?? [])
    }
    try await refresh("One")
    let probe = RegionProbe(database, accountID: seed.accountId)
    try await refresh("One")
    #expect(probe.changes == 0)
    try await refresh("Renamed")
    #expect(probe.changes == 1)
    try await refresh(nil)
    #expect(probe.changes == 2)
    try await refresh(nil)
    #expect(probe.changes == 2)
    try await refresh("Renamed")
    #expect(probe.changes == 3)
  }

  /// `.serverEpisodes` names the episode columns it observes. A column the episode reads come to
  /// use must join that list, or Spotlight stops seeing its edits.
  @Test func theObservedEpisodeColumnsCoverEveryColumnTheEpisodeReadsUse() async throws {
    let seed = try await ReadingSeed.make()
    let account = seed.accountId
    try await seed.database.dbWriter.read { db in
      let observed = try SpotlightLibraryReader.structureRegion(accountID: account)
        .reduce(into: DatabaseRegion()) { $0.formUnion(try $1.databaseRegion(db)) }
      let columns = try db.columns(in: "podcastEpisode").map(\.name)
      for sql in [
        SpotlightLibraryReader.serverEpisodes, SpotlightLibraryReader.selectedEpisodes,
        SpotlightLibraryReader.personalServerEpisodes,
      ] {
        for filter in [SpotlightLibraryReader.personalFilter, SpotlightLibraryReader.matchFilter] {
          let read = try db.makeStatement(sql: sql + filter).databaseRegion
          for column in columns {
            let edit = DatabaseEventKind.update(tableName: "podcastEpisode", columnNames: [column])
            if read.isModified(byEventsOfKind: edit) {
              #expect(observed.isModified(byEventsOfKind: edit), "podcastEpisode.\(column)")
            }
          }
        }
      }
    }
  }
}

// MARK: - Episode projection

extension SpotlightLibraryReaderTests {
  /// The continue-listening winner is the show's most recently heard unfinished episode, chosen
  /// among visible shows only, and a busier show never moves another show's winner.
  @Test func continueEpisodeIsEachShowsMostRecentProgress() async throws {
    let seed = try await ReadingSeed.make()
    let quiet = try seed.item("quiet", .podcast)
    let busy = try seed.item("busy", .podcast)
    let hidden = try seed.item("hidden", .podcast, softDeleted: true)
    let older = try await seed.episode(of: quiet, "q-old", title: "Old", publishedAt: Date(timeIntervalSince1970: 1))
    let newer = try await seed.episode(of: quiet, "q-new", title: "New", publishedAt: Date(timeIntervalSince1970: 2))
    try await seed.progress(
      quiet, episode: older, currentTime: 5, isFinished: false, localSequence: 2,
      lastActivityAt: Date(timeIntervalSince1970: 200))
    try await seed.progress(
      quiet, episode: newer, currentTime: 5, isFinished: false, localSequence: 1,
      lastActivityAt: Date(timeIntervalSince1970: 100))
    for index in 1...5 {
      let id = try await seed.episode(of: busy, "b-\(index)", title: "Busy")
      try await seed.progress(
        busy, episode: id, currentTime: 5, isFinished: false, localSequence: Int64(index),
        lastActivityAt: Date(timeIntervalSince1970: Double(1_000 + index)))
    }
    let gone = try await seed.episode(of: hidden, "h", title: "Hidden")
    try await seed.progress(
      hidden, episode: gone, currentTime: 5, isFinished: false, lastActivityAt: Date(timeIntervalSince1970: 9_999))

    let reader = SpotlightLibraryReader(database: seed.database, digester: Probe())
    let rows = try await reader.entries(accountID: seed.accountId, personalOnly: true)
    #expect(rows.filter(\.continueEpisode).compactMap(\.episodeID).sorted() == ["b-5", "q-old"])
    #expect(rows.filter(\.inProgress).count == 7)
    #expect(rows.contains { $0.itemID == "hidden" } == false)
  }

  @Test func kindScopedReadsSkipOtherStatements() async throws {
    let seed = try await ReadingSeed.make()
    try seed.item("book")
    let show = try seed.item("show", .podcast)
    _ = try await seed.episode(of: show, "ep", title: "Episode")
    let reader = SpotlightLibraryReader(database: seed.database, digester: Probe())
    let episodes = try await reader.entries(accountID: seed.accountId, personalOnly: true, kinds: [.episode])
    #expect(episodes.map(\.kind) == [.episode])
    let books = try await reader.entries(accountID: seed.accountId, personalOnly: true, kinds: [.book])
    #expect(books.map(\.kind) == [.book])
  }

  @Test func playableReadsOnlyThePlayingEpisode() async throws {
    let seed = try await ReadingSeed.make()
    try seed.item("book")
    let show = try seed.item("show", .podcast)
    for index in 1...30 { _ = try await seed.episode(of: show, "ep-\(index)", title: "Episode \(index)") }
    let reader = SpotlightLibraryReader(database: seed.database, digester: Probe())
    let episode = try await reader.playable(accountID: seed.accountId, itemID: "show", episodeID: "ep-27")
    #expect(episode?.episodeID == "ep-27")
    #expect(episode?.kind == .episode)
    let book = try await reader.playable(accountID: seed.accountId, itemID: "book", episodeID: nil)
    #expect(book?.kind == .book)
    #expect(try await reader.playable(accountID: seed.accountId, itemID: "show", episodeID: "missing") == nil)
    #expect(try await reader.playable(accountID: seed.accountId, itemID: "show", episodeID: nil) == nil)
    let resolved = try await reader.entries(
      accountID: seed.accountId, personalOnly: false, itemIDs: ["show"], kinds: [.episode], episodeIDs: ["ep-3"])
    #expect(resolved.compactMap(\.episodeID) == ["ep-3"])
  }
}
