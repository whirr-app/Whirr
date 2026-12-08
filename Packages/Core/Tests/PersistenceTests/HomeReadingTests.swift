import Foundation
import GRDB
import Synchronization
import TestSupport
import Testing

@testable import Persistence

/// `HomeReading`'s account-scoped, cross-library Home projections: continue reading, continue
/// listening, continue series, recently added, new podcast episodes, downloaded. GRDB
/// `ValueObservation` is bridged to `AsyncStream`, so only plain `HomeItem` values cross the
/// boundary.
@Suite(.timeLimit(.minutes(1))) struct HomeReadingTests {

  // MARK: - Continue reading

  @Test("continue reading orders EPUB progress by server update, falls back to local sequence, and limits")
  func continueReadingOrdersFiltersAndLimits() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)

    let serverOlder = try seed.item("server-older", .ebook)
    try await seed.progress(
      serverOlder, currentTime: 0, ebookProgress: 0.2, isFinished: false, localSequence: 100,
      serverUpdatedAt: Date(timeIntervalSince1970: 1_000))

    let serverNewer = try seed.item("server-newer", .ebook)
    try await seed.progress(
      serverNewer, currentTime: 0, ebookProgress: 0.3, isFinished: false, localSequence: 1,
      serverUpdatedAt: Date(timeIntervalSince1970: 2_000))

    let fallbackLow = try seed.item("fallback-low", .ebook)
    try await seed.progress(fallbackLow, currentTime: 0, ebookProgress: 0.4, isFinished: false, localSequence: 2)

    let fallbackHigh = try seed.item("fallback-high", .ebook)
    try await seed.progress(fallbackHigh, currentTime: 0, ebookProgress: 0.5, isFinished: false, localSequence: 3)

    var iterator = reading.observeContinueReading(category: nil, limit: 3).makeAsyncIterator()
    let result = try #require(await iterator.next())
    #expect(result.map(\.serverItemId) == ["server-newer", "server-older", "fallback-high"])

    var limited = reading.observeContinueReading(category: nil, limit: 1).makeAsyncIterator()
    #expect(try #require(await limited.next()).map(\.serverItemId) == ["server-newer"])
  }

  @Test("continue reading includes ebooks and bundled EPUB audiobooks but excludes podcasts")
  func continueReadingIncludesEPUBCategoriesAndExcludesPodcasts() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)

    let ebook = try seed.item("ebook", .ebook)
    try await seed.progress(ebook, currentTime: 0, ebookProgress: 0.25, isFinished: false, localSequence: 1)

    let bundledRow = try seed.item("bundled", ebookFormat: "epub")
    try await seed.progress(bundledRow, currentTime: 0, ebookProgress: 0.5, isFinished: false, localSequence: 2)

    let pdfSidecarRow = try seed.item("pdf-sidecar", ebookFormat: "pdf")
    try await seed.progress(pdfSidecarRow, currentTime: 0, ebookProgress: 0.6, isFinished: false, localSequence: 3)

    let podcastRow = try seed.item("podcast", .podcast, ebookFormat: "epub")
    try await seed.progress(podcastRow, currentTime: 0, ebookProgress: 0.75, isFinished: false, localSequence: 4)

    var iterator = reading.observeContinueReading(category: nil, limit: 10).makeAsyncIterator()
    let result = try #require(await iterator.next())
    #expect(result.map(\.serverItemId) == ["bundled", "ebook"])
    #expect(result.map(\.category) == [.audiobook, .ebook])
    #expect(result.map(\.hasReadableEbook) == [true, true])
  }

  @Test("ebook Home filters include mixed items while Continue Listening stays identity-strict")
  func ebookHomeFiltersIncludeMixedItemsExceptContinueListening() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)
    let downloadStore = try DownloadStore(database: seed.database)

    let mixedRow = try seed.item("mixed", ebookFormat: "epub", addedAt: Date(timeIntervalSince1970: 1_000))
    try await seed.progress(mixedRow, currentTime: 0, ebookProgress: 0.25, isFinished: false, localSequence: 1)
    try seed.completeDownload(downloadStore, mixedRow)

    let pdfSidecarRow = try seed.item("pdf-sidecar", ebookFormat: "pdf", addedAt: Date(timeIntervalSince1970: 2_000))
    try seed.completeDownload(downloadStore, pdfSidecarRow)

    var readingIterator = reading.observeContinueReading(category: .ebook, limit: 10).makeAsyncIterator()
    #expect(try #require(await readingIterator.next()).map(\.serverItemId) == ["mixed"])

    var recentIterator = reading.observeRecentlyAdded(category: .ebook, limit: 10).makeAsyncIterator()
    #expect(try #require(await recentIterator.next()).map(\.serverItemId) == ["mixed"])

    var downloadedIterator = reading.observeDownloaded(category: .ebook, limit: 10).makeAsyncIterator()
    #expect(try #require(await downloadedIterator.next()).map(\.serverItemId) == ["mixed"])

    let listeningRow = try seed.item("listening-only", ebookFormat: "epub")
    try await seed.progress(listeningRow, currentTime: 120, ebookProgress: nil, isFinished: false, localSequence: 2)

    var listeningIterator = reading.observeContinueListening(category: .ebook, limit: 10).makeAsyncIterator()
    #expect(try #require(await listeningIterator.next()).isEmpty)
  }

  @Test("continue reading and continue listening keep audio-only and ebook-only progress separate")
  func readingAndListeningUseTheirOwnProgressFields() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)

    let audioOnly = try seed.item("audio-only")
    try await seed.progress(audioOnly, currentTime: 120, ebookProgress: nil, isFinished: false, localSequence: 1)

    let ebookOnly = try seed.item("ebook-only", .ebook)
    try await seed.progress(ebookOnly, currentTime: 0, ebookProgress: 0.2, isFinished: false, localSequence: 2)

    var listeningIterator = reading.observeContinueListening(category: nil, limit: 10).makeAsyncIterator()
    #expect(try #require(await listeningIterator.next()).map(\.serverItemId) == ["audio-only"])
    var readingIterator = reading.observeContinueReading(category: nil, limit: 10).makeAsyncIterator()
    #expect(try #require(await readingIterator.next()).map(\.serverItemId) == ["ebook-only"])
  }

  @Test("a finished bundled EPUB audiobook leaves both continuation shelves")
  func finishedBundledEPUBLeavesBothShelves() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)

    let row = try seed.item("finished-bundled", ebookFormat: "epub")
    try await seed.progress(row, currentTime: 1_800, ebookProgress: 1, isFinished: true, localSequence: 1)

    var readingIterator = reading.observeContinueReading(category: nil, limit: 10).makeAsyncIterator()
    #expect(try #require(await readingIterator.next()).isEmpty)
    var listeningIterator = reading.observeContinueListening(category: nil, limit: 10).makeAsyncIterator()
    #expect(try #require(await listeningIterator.next()).isEmpty)
  }

  @Test("adding Continue Reading does not change existing Home projections")
  func existingHomeProjectionsRemainValueEquivalent() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)
    let downloadStore = try DownloadStore(database: seed.database)

    let item = try seed.item("existing")
    try await seed.progress(item, currentTime: 120, isFinished: false, localSequence: 4)
    try seed.completeDownload(downloadStore, item)

    let expected = HomeItem(
      serverItemId: "existing", title: "existing", author: nil, category: .audiobook,
      durationSeconds: nil, progressSeconds: 120, isFinished: false, addedAt: nil,
      isDownloaded: true, audioDownloaded: true)
    let expectedListening = HomeItem(
      serverItemId: "existing", title: "existing", author: nil, category: .audiobook,
      durationSeconds: nil, progressSeconds: 120, isFinished: false, addedAt: nil,
      isDownloaded: true, audioDownloaded: true,
      progressRecency: HomeReadingFixtures.activityStamp(for: 4))
    var listeningIterator = reading.observeContinueListening(category: nil, limit: 10).makeAsyncIterator()
    #expect(try #require(await listeningIterator.next()) == [expectedListening])
    var recentIterator = reading.observeRecentlyAdded(category: nil, limit: 10).makeAsyncIterator()
    #expect(try #require(await recentIterator.next()) == [expected])
    var downloadedIterator = reading.observeDownloaded(category: nil, limit: 10).makeAsyncIterator()
    #expect(try #require(await downloadedIterator.next()) == [expected])
  }

  @Test("Home rows carry the item's server updatedAt as the cover revision source")
  func homeRowsCarryServerUpdatedAt() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let updatedAt = Date(timeIntervalSince1970: 1_790_000_000)
    let itemID = try seed.item("item-1", addedAt: now.addingTimeInterval(-86_400), serverUpdatedAt: updatedAt)
    try await seed.progress(itemID, currentTime: 120, isFinished: false, localSequence: 1)

    var listening = reading.observeContinueListening(category: nil, limit: 10).makeAsyncIterator()
    let listeningRows = try #require(await listening.next())
    let listeningRow = try #require(listeningRows.first)
    var added =
      reading
      .observeRecentlyAdded(category: .audiobook, limit: 10, since: now.addingTimeInterval(-7 * 86_400))
      .makeAsyncIterator()
    let addedRows = try #require(await added.next())
    let addedRow = try #require(addedRows.first)

    #expect(listeningRow.serverUpdatedAt == updatedAt)
    #expect(listeningRow.itemSummary.serverUpdatedAt == updatedAt)
    #expect(addedRow.serverUpdatedAt == updatedAt)
  }

  // MARK: - Snapshot dedup

  // One stream per test: five concurrent ValueObservations on a single in-memory DatabaseQueue
  // deadlock the suite under test parallelism, so each stream proves its dedup in isolation.

  @Test("continue listening suppresses equivalent snapshots but emits changed ones")
  func continueListeningSuppressesEquivalentSnapshots() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)
    let itemID = try seed.item("item-1", title: "Initial")
    try await seed.progress(itemID, currentTime: 120, isFinished: false, localSequence: 1)

    let observations = PersistenceObservationCollector(
      reading.observeContinueListening(category: nil, limit: 10))
    try await HomeReadingFixtures.expectDedupThenChange(
      observations, seed: seed, itemId: itemID)
  }

  @Test("continue reading suppresses equivalent snapshots but emits changed ones")
  func continueReadingSuppressesEquivalentSnapshots() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)
    let itemID = try seed.item("item-1", title: "Initial", ebookFormat: "epub")
    try await seed.progress(itemID, currentTime: 0, ebookProgress: 0.2, isFinished: false, localSequence: 1)

    let observations = PersistenceObservationCollector(
      reading.observeContinueReading(category: nil, limit: 10))
    try await HomeReadingFixtures.expectDedupThenChange(
      observations, seed: seed, itemId: itemID)
  }

  @Test("continue series suppresses equivalent snapshots but emits changed ones")
  func continueSeriesSuppressesEquivalentSnapshots() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)
    let predecessorID = try seed.item("series-1", seriesName: "Home Series #1")
    try await seed.progress(predecessorID, currentTime: 1_800, isFinished: true, localSequence: 1)
    let nextBookID = try seed.item("series-2", title: "Initial", seriesName: "Home Series #2")

    let observations = PersistenceObservationCollector(
      reading.observeContinueSeries(category: nil, limit: 10))
    try await HomeReadingFixtures.expectDedupThenChange(
      observations, seed: seed, itemId: nextBookID)
  }

  @Test("recently added suppresses equivalent snapshots but emits changed ones")
  func recentlyAddedSuppressesEquivalentSnapshots() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)
    let itemID = try seed.item("item-1", title: "Initial", addedAt: Date(timeIntervalSince1970: 2_000))

    let observations = PersistenceObservationCollector(
      reading.observeRecentlyAdded(category: nil, limit: 10))
    try await HomeReadingFixtures.expectDedupThenChange(
      observations, seed: seed, itemId: itemID)
  }

  @Test("downloaded suppresses equivalent snapshots but emits changed ones")
  func downloadedSuppressesEquivalentSnapshots() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)
    let downloadStore = try DownloadStore(database: seed.database)
    let itemID = try seed.item("item-1", title: "Initial")
    try seed.completeDownload(downloadStore, itemID)

    let observations = PersistenceObservationCollector(
      reading.observeDownloaded(category: nil, limit: 10))
    try await HomeReadingFixtures.expectDedupThenChange(
      observations, seed: seed, itemId: itemID)
  }

  // MARK: - Continue listening

  @Test("continue listening returns in-progress, unfinished items, most-recently-progressed first")
  func continueListeningOrdersByLocalSequenceDescending() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)

    let started = try seed.item("started")
    let finished = try seed.item("finished")
    try seed.item("never-started")
    let olderProgress = try seed.item("older-progress")

    var iterator = reading.observeContinueListening(category: nil, limit: 10).makeAsyncIterator()
    let initial = try #require(await iterator.next())
    #expect(initial.isEmpty)

    // Older progress first (lower localSequence), then the more recently progressed item.
    try await seed.progress(olderProgress, currentTime: 30, isFinished: false, localSequence: 1)
    _ = try #require(await iterator.next())

    try await seed.progress(started, currentTime: 120, isFinished: false, localSequence: 2)
    let afterStarted = try #require(await iterator.next())
    #expect(afterStarted.map(\.serverItemId) == ["started", "older-progress"])

    // Finished and never-started items never appear.
    try await seed.progress(finished, currentTime: 500, isFinished: true, localSequence: 3)
    try seed.item("never-started")
    // Neither write changes Continue Listening: the finished item was already absent and the
    // never-started item still has no progress. Do not await an emission for either commit.
    try await seed.progress(started, currentTime: 180, isFinished: false, localSequence: 4)
    let afterProgressChange = try #require(await iterator.next())
    #expect(afterProgressChange.map(\.serverItemId).sorted() == ["older-progress", "started"])
    #expect(afterProgressChange.first(where: { $0.serverItemId == "started" })?.progressSeconds == 180)
  }

  @Test("continue listening orders server progress by the item last listened")
  func continueListeningOrdersByServerUpdatedAtDescending() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)

    let alphabeticallyFirst = try seed.item("alpha")
    let listenedLast = try seed.item("zulu")

    try await seed.progress(
      alphabeticallyFirst, currentTime: 30, isFinished: false, localSequence: 0,
      serverUpdatedAt: Date(timeIntervalSince1970: 1_000))
    try await seed.progress(
      listenedLast, currentTime: 60, isFinished: false, localSequence: 0,
      serverUpdatedAt: Date(timeIntervalSince1970: 2_000))

    var iterator = reading.observeContinueListening(category: nil, limit: 10).makeAsyncIterator()
    let result = try #require(await iterator.next())

    #expect(result.map(\.serverItemId) == ["zulu", "alpha"])
  }

  /// The carousel is ordered by listening, and listening is a local event: a tick never reaches
  /// the server before the row is redrawn, and the pull that follows keeps the local value and so
  /// writes no `serverUpdatedAt`. Ordering has to follow the local `lastActivityAt` stamp, or the
  /// item being played right now never moves to the front.
  @Test("continue listening puts the item played most recently first")
  func continueListeningOrdersByMostRecentLocalPlayback() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)
    let outbox = try OutboxStore(database: seed.database)
    let sessions = PlaybackSessionStore(database: seed.database, outbox: outbox)

    let staleServerNewest = try seed.item("server-newest")
    let playedNow = try seed.item("played-now")

    // The item the reader is not touching carries both the newest server timestamp and the
    // higher per-row edit counter, so ordering by either would put it first.
    try await seed.progress(
      staleServerNewest, currentTime: 30, isFinished: false, localSequence: 40,
      serverUpdatedAt: Date(timeIntervalSince1970: 2_000), lastActivityAt: Date(timeIntervalSince1970: 2_000))
    try await seed.progress(
      playedNow, currentTime: 60, isFinished: false, localSequence: 1,
      serverUpdatedAt: Date(timeIntervalSince1970: 1_000), lastActivityAt: Date(timeIntervalSince1970: 1_000))

    var iterator = reading.observeContinueListening(category: nil, limit: 10).makeAsyncIterator()
    #expect(try #require(await iterator.next()).map(\.serverItemId) == ["server-newest", "played-now"])

    _ = try sessions.recordSessionlessTick(
      accountId: seed.accountId, itemId: playedNow, podcastEpisodeId: nil,
      serverItemId: "played-now",
      tick: PlaybackTick(
        globalPosition: 90, isFinished: false, deltaSecondsSinceLastTick: 30, localSequence: 2,
        originKey: "client-uuid", segmentKey: "seg-1",
        now: Date(timeIntervalSince1970: 3_000)))

    #expect(try #require(await iterator.next()).map(\.serverItemId) == ["played-now", "server-newest"])
  }

  @Test("continue listening excludes known-duration audio with under one minute remaining")
  func continueListeningUsesOneMinuteRemainingBoundary() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)

    let underOneMinuteID = try seed.item("under-one-minute", durationSeconds: 600)
    try await seed.progress(underOneMinuteID, currentTime: 541, isFinished: false, localSequence: 4)

    let exactlyOneMinuteID = try seed.item("exactly-one-minute", durationSeconds: 600)
    try await seed.progress(exactlyOneMinuteID, currentTime: 540, isFinished: false, localSequence: 3)

    let beyondDurationID = try seed.item("beyond-duration", durationSeconds: 600)
    try await seed.progress(beyondDurationID, currentTime: 601, isFinished: false, localSequence: 2)

    let unknownDuration = try seed.item("unknown-duration")
    try await seed.progress(unknownDuration, currentTime: 120, isFinished: false, localSequence: 1)

    let showID = try seed.item("podcast-under-one-minute", .podcast, title: "Podcast")
    let episodeID = try await seed.episode(of: showID, "episode-1", title: "Episode", durationSeconds: 1_800)
    try await seed.progress(showID, episode: episodeID, currentTime: 1_741, isFinished: false, localSequence: 5)

    let exactPodcast = try seed.item("podcast-exactly-one-minute", .podcast)
    let exactEpisodeID = try await seed.episode(
      of: exactPodcast, "episode-exact", title: "Exact", durationSeconds: 1_800)
    try await seed.progress(
      exactPodcast, episode: exactEpisodeID, currentTime: 1_740, isFinished: false, localSequence: 6)

    let unknownPodcast = try seed.item("podcast-unknown-duration", .podcast)
    let unknownEpisodeID = try await seed.episode(
      of: unknownPodcast, "episode-unknown", title: "Unknown", durationSeconds: nil)
    try await seed.progress(
      unknownPodcast, episode: unknownEpisodeID, currentTime: 120, isFinished: false, localSequence: 7)

    var iterator = reading.observeContinueListening(category: nil, limit: 10).makeAsyncIterator()
    let result = try #require(await iterator.next())

    #expect(
      result.map(\.serverItemId) == [
        "podcast-unknown-duration", "podcast-exactly-one-minute", "exactly-one-minute",
        "unknown-duration",
      ])
  }

  @Test("continue listening excludes server-hidden progress and local playback makes it visible again")
  func continueListeningHonorsAndClearsServerHiddenState() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)
    let outbox = try OutboxStore(database: seed.database)
    let sessions = PlaybackSessionStore(database: seed.database, outbox: outbox)
    let itemID = try seed.item("hidden-book", durationSeconds: 600)
    try await seed.progress(itemID, currentTime: 120, isFinished: false, localSequence: 1)
    try await seed.database.writeAsync { db in
      try db.execute(
        sql: "UPDATE mediaProgress SET hideFromContinueListening = 1 WHERE itemId = ?",
        arguments: [itemID])
    }

    var iterator = reading.observeContinueListening(category: nil, limit: 10).makeAsyncIterator()
    #expect(try #require(await iterator.next()).isEmpty)

    _ = try sessions.recordSessionlessTick(
      accountId: seed.accountId, itemId: itemID, podcastEpisodeId: nil, serverItemId: "hidden-book",
      tick: PlaybackTick(
        globalPosition: 180, isFinished: false, deltaSecondsSinceLastTick: 60, localSequence: 2,
        originKey: "client-uuid", segmentKey: "segment-1",
        now: Date(timeIntervalSince1970: 2)))

    let visible = try #require(await iterator.next())
    #expect(visible.map(\.serverItemId) == ["hidden-book"])
    #expect(
      try seed.database.read { db in
        try Bool.fetchOne(
          db, sql: "SELECT hideFromContinueListening FROM mediaProgress WHERE itemId = ?",
          arguments: [itemID])
      } == false)
  }

  @Test("Home projections resolve download state without a per-row SELECT")
  func homeProjectionAvoidsDownloadStateNPlusOne() async throws {
    let seed = try await ReadingSeed.make()

    for index in 0..<4 {
      try seed.item("item-\(index)", addedAt: Date(timeIntervalSince1970: Double(index + 1)))
    }

    let statements = Mutex<[String]>([])
    let expandedStatements = Mutex<[String]>([])
    try await seed.database.writeAsync { db in
      db.trace { event in
        guard case .statement(let statement) = event else { return }
        statements.withLock { $0.append(statement.sql) }
        expandedStatements.withLock { $0.append(statement.expandedSQL) }
      }
    }

    let reading = DefaultHomeReading(database: seed.database)
    var iterator = reading.observeRecentlyAdded(category: nil, limit: 10).makeAsyncIterator()
    #expect(try #require(await iterator.next()).count == 4)

    let perRowDownloadQueries = statements.withLock {
      $0.filter { $0.contains("SELECT state FROM download WHERE itemId = ?") }.count
    }
    #expect(perRowDownloadQueries == 0)

    let projectionSQL = try #require(
      expandedStatements.withLock {
        $0.first { $0.contains("item.addedAt AS addedAt") && $0.contains("AS isDownloaded") }
      })
    let plan = try seed.database.read { db in
      try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN \(projectionSQL)")
        .map { $0["detail"] as String }
    }
    #expect(
      plan.contains {
        $0.contains("CORRELATED SCALAR SUBQUERY") && $0.localizedCaseInsensitiveContains("download")
      } == false,
      "download completeness should be aggregated once, not rescanned for every Home row")
  }

  @Test("continue listening filters by category in SQL before the limit is applied")
  func continueListeningFiltersByCategoryBeforeLimit() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)

    // Three audiobooks progress more recently than the one podcast, so an unfiltered top-1 by
    // localSequence would never include the podcast, which proves the filter runs before the limit.
    let podcast = try seed.item("podcast-1", .podcast)
    let episodeID = try await seed.episode(of: podcast, "episode-1", title: "Episode 1", durationSeconds: 1_800)
    try await seed.progress(podcast, episode: episodeID, currentTime: 10, isFinished: false, localSequence: 1)
    for index in 0..<3 {
      let book = try seed.item("book-\(index)")
      try await seed.progress(book, currentTime: 10, isFinished: false, localSequence: Int64(index) + 2)
    }

    var iterator =
      reading.observeContinueListening(category: .podcast, limit: 1).makeAsyncIterator()
    let result = try #require(await iterator.next())
    #expect(result.map(\.serverItemId) == ["podcast-1"])
    #expect(result.first?.episodeID == "episode-1")
  }

  @Test("podcast continuation selects each show's most recently sequenced unfinished episode")
  func podcastContinuationSelectsLatestUnfinishedEpisodePerShow() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)

    let firstShowRow = try seed.item("show-1", .podcast, title: "First Show", author: "First Host")
    let olderEpisode = try await seed.episode(of: firstShowRow, "older", title: "Older Episode", durationSeconds: 1_200)
    let newestFinishedEpisode = try await seed.episode(
      of: firstShowRow, "newest-finished", title: "Newest Finished", durationSeconds: 1_800)
    let selectedEpisode = try await seed.episode(
      of: firstShowRow, "selected", title: "Selected Episode", durationSeconds: 2_400)

    try await seed.progress(firstShowRow, episode: olderEpisode, currentTime: 120, isFinished: false, localSequence: 2)
    try await seed.progress(
      firstShowRow, episode: newestFinishedEpisode, currentTime: 1_800, isFinished: true, localSequence: 9)
    try await seed.progress(
      firstShowRow, episode: selectedEpisode, currentTime: 600, isFinished: false, localSequence: 7)

    let secondShow = try seed.item("show-2", .podcast)
    let secondEpisode = try await seed.episode(
      of: secondShow, "second-show-episode", title: "Second Show Episode", durationSeconds: 3_000)
    try await seed.progress(secondShow, episode: secondEpisode, currentTime: 300, isFinished: false, localSequence: 8)

    var iterator = reading.observeContinueListening(category: .podcast, limit: 10).makeAsyncIterator()
    let result = try #require(await iterator.next())

    #expect(result.map(\.serverItemId) == ["show-2", "show-1"])
    #expect(result.map(\.episodeID) == ["second-show-episode", "selected"])
    #expect(result.map(\.episodeTitle) == ["Second Show Episode", "Selected Episode"])
    #expect(result[1].title == "First Show")
    #expect(result[1].author == "First Host")
    #expect(result[1].durationSeconds == 2_400)
    #expect(result[1].progressSeconds == 600)
    #expect(result[1].isFinished == false)
  }

  @Test("audiobook continuation retains item progress and carries no episode identity")
  func audiobookContinuationRetainsItemProgress() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)
    let stored = try seed.item("book", title: "Book Title", durationSeconds: 7_200)
    try await seed.progress(stored, currentTime: 900, isFinished: false, localSequence: 3)

    var iterator = reading.observeContinueListening(category: .audiobook, limit: 10).makeAsyncIterator()
    let result = try #require(await iterator.next())
    let projected = try #require(result.first)

    #expect(projected.title == "Book Title")
    #expect(projected.durationSeconds == 7_200)
    #expect(projected.progressSeconds == 900)
    #expect(projected.episodeID == nil)
    #expect(projected.episodeTitle == nil)
  }

  /// Pins the consequence of `AND item.mediaKind <> 'podcast'` on the item-level Continue
  /// Listening branch: a podcast with only legacy item-level progress (no episode row for the
  /// episode-aware branch to select) is absent from Continue Listening. The audiobook control with
  /// identical item-level progress must still appear, and the same podcast row is present and
  /// projectable through Recently Added.
  @Test("a podcast with only legacy item-level progress is excluded from continue listening")
  func podcastWithOnlyItemLevelProgressIsExcludedFromContinueListening() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)

    let storedShow = try seed.item(
      "podcast-legacy", .podcast, title: "Legacy Show", addedAt: Date(timeIntervalSince1970: 3_000))
    try await seed.progress(storedShow, currentTime: 300, isFinished: false, localSequence: 5)

    let book = try seed.item("book")
    try await seed.progress(book, currentTime: 300, isFinished: false, localSequence: 4)

    var iterator = reading.observeContinueListening(category: nil, limit: 10).makeAsyncIterator()
    let continueListening = try #require(await iterator.next())
    #expect(continueListening.map(\.serverItemId) == ["book"])

    var podcastIterator =
      reading.observeContinueListening(category: .podcast, limit: 10).makeAsyncIterator()
    #expect(try #require(await podcastIterator.next()).isEmpty)

    // The exclusion is the media-kind predicate, not a missing fixture: Recently Added joins and
    // projects the same item-level progress row.
    var addedIterator =
      reading.observeRecentlyAdded(category: .podcast, limit: 10).makeAsyncIterator()
    let added = try #require(await addedIterator.next())
    #expect(added.map(\.serverItemId) == ["podcast-legacy"])
    #expect(added.first?.progressSeconds == 300)
  }

  // MARK: - Recently added

  @Test("recent podcast episodes are scoped to the seven-day cutoff and include show context")
  func recentPodcastEpisodesUsePublishedAtCutoff() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)
    let storedShow = try seed.item(
      "show-1", .podcast, title: "Signal House", author: "Host",
      serverUpdatedAt: Date(timeIntervalSince1970: 1_790_000_000))
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let cutoff = now.addingTimeInterval(-7 * 24 * 60 * 60)
    let newEpisode = try await seed.episode(
      of: storedShow, "new", title: "The New One", durationSeconds: 1_200, publishedAt: now.addingTimeInterval(-86_400))
    _ = newEpisode
    _ = try await seed.episode(
      of: storedShow, "old", title: "The Old One", durationSeconds: 1_200, publishedAt: cutoff.addingTimeInterval(-1))

    var iterator =
      reading.observeNewPodcastEpisodes(cutoff: { cutoff }, limit: 10).makeAsyncIterator()
    let episodes = try #require(await iterator.next())

    #expect(episodes.map(\.episodeID) == ["new"])
    #expect(episodes.first?.itemID == "show-1")
    #expect(episodes.first?.showTitle == "Signal House")
    #expect(episodes.first?.showAuthor == "Host")
    #expect(episodes.first?.showServerUpdatedAt == Date(timeIntervalSince1970: 1_790_000_000))
  }

  @Test("Home's item and episode projections floor playback position to the minute")
  func homeProjectionsFloorPlaybackPosition() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)
    let storedBook = try seed.item("book", durationSeconds: 7_200)
    try await seed.progress(storedBook, currentTime: 930.5, isFinished: false, localSequence: 1)
    let storedShow = try seed.item("show", .podcast)
    let showId = storedShow
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let cutoff = now.addingTimeInterval(-7 * 86_400)
    let episodeId = try await seed.episode(
      of: showId, "playing", title: "Playing", durationSeconds: 1_800, publishedAt: now.addingTimeInterval(-86_400))
    try await seed.progress(showId, episode: episodeId, currentTime: 754.3, isFinished: false, localSequence: 1)

    var continueIterator =
      reading.observeContinueListening(category: .audiobook, limit: 10).makeAsyncIterator()
    #expect(try #require(await continueIterator.next()).first?.progressSeconds == 900)
    var episodeIterator =
      reading.observeNewPodcastEpisodes(cutoff: { cutoff }, limit: 10).makeAsyncIterator()
    #expect(try #require(await episodeIterator.next()).first?.progressSeconds == 720)
  }

  /// Latest episodes is a queue of what is left to listen to, not an archive of what was published:
  /// marking an episode finished takes it out of the list. Part-played and untouched episodes both
  /// stay, so an episode with real audio left is not lost by pausing partway through it.
  @Test("finished episodes drop out of the latest-episodes projection")
  func recentPodcastEpisodesExcludeFinishedOnes() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)
    let storedShow = try seed.item("show-1", .podcast, title: "Signal House")
    let showId = storedShow
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let cutoff = now.addingTimeInterval(-7 * 86_400)
    let finishedId = try await seed.episode(
      of: showId, "finished", title: "Heard It", durationSeconds: 1_800, publishedAt: now.addingTimeInterval(-86_400))
    let partPlayedId = try await seed.episode(
      of: showId, "part-played", title: "Halfway", durationSeconds: 1_800,
      publishedAt: now.addingTimeInterval(-2 * 86_400))
    _ = try await seed.episode(
      of: showId, "fresh", title: "Not Started", durationSeconds: 1_800,
      publishedAt: now.addingTimeInterval(-3 * 86_400))
    try await seed.progress(showId, episode: partPlayedId, currentTime: 900, isFinished: false, localSequence: 1)

    var iterator =
      reading.observeNewPodcastEpisodes(cutoff: { cutoff }, limit: 10).makeAsyncIterator()
    #expect(
      try #require(await iterator.next()).map(\.episodeID) == ["finished", "part-played", "fresh"])

    try await seed.progress(showId, episode: finishedId, currentTime: 1_800, isFinished: true, localSequence: 1)

    let remaining = try #require(await iterator.next())
    #expect(remaining.map(\.episodeID) == ["part-played", "fresh"])
    #expect(remaining.map(\.progressSeconds) == [900, 0])
  }

  /// Same product policy Continue Listening applies: trailing audio below one minute is adverts,
  /// credits or silence, so an episode inside its final minute is done and leaves the queue. The
  /// two shelves have to agree: an episode hidden from one and left in the other is what a sleep
  /// timer expiring at the end of an episode would produce.
  @Test("episodes inside their final minute drop out of the latest-episodes projection")
  func recentPodcastEpisodesExcludeNearlyFinishedOnes() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)
    let storedShow = try seed.item("show-1", .podcast, title: "Signal House")
    let showId = storedShow
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let cutoff = now.addingTimeInterval(-7 * 86_400)
    let trailingId = try await seed.episode(
      of: showId, "trailing", title: "Only Adverts Left", durationSeconds: 1_800,
      publishedAt: now.addingTimeInterval(-86_400))
    let remainingId = try await seed.episode(
      of: showId, "remaining", title: "Still Has Audio", durationSeconds: 1_800,
      publishedAt: now.addingTimeInterval(-2 * 86_400))
    // No declared duration: "how much is left" is unanswerable, so the episode must stay.
    let unknownId = try await seed.episode(
      of: showId, "unknown", title: "No Duration", durationSeconds: nil,
      publishedAt: now.addingTimeInterval(-3 * 86_400))
    try await seed.progress(showId, episode: trailingId, currentTime: 1_759, isFinished: false, localSequence: 1)
    try await seed.progress(showId, episode: remainingId, currentTime: 1_740, isFinished: false, localSequence: 1)
    try await seed.progress(showId, episode: unknownId, currentTime: 1_799, isFinished: false, localSequence: 1)

    var iterator =
      reading.observeNewPodcastEpisodes(cutoff: { cutoff }, limit: 10).makeAsyncIterator()

    #expect(try #require(await iterator.next()).map(\.episodeID) == ["remaining", "unknown"])
  }

  @Test("the podcast cutoff is re-evaluated per emission, not frozen at subscribe time")
  func podcastCutoffAdvancesWhileSubscribed() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)
    let storedShow = try seed.item("show-1", .podcast, title: "Signal House")
    let showId = storedShow
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    // Six days old at `start`, eight once the clock moves: inside the window, then outside it.
    _ = try await seed.episode(
      of: showId, "ageing", title: "Ageing Out", durationSeconds: 1_200,
      publishedAt: start.addingTimeInterval(-6 * 86_400))

    let clock = TestClock(start)
    var iterator =
      reading
      .observeNewPodcastEpisodes(
        cutoff: { clock.now.addingTimeInterval(-7 * 86_400) }, limit: 10
      )
      .makeAsyncIterator()
    #expect(try #require(await iterator.next()).map(\.episodeID) == ["ageing"])

    clock.advance(by: 2 * 86_400)
    // Any write to the observed region re-runs the fetch; the cutoff has to move with it rather
    // than stay pinned to the moment the caller subscribed.
    _ = try await seed.episode(
      of: showId, "ancient", title: "Ancient History", durationSeconds: 1_200,
      publishedAt: start.addingTimeInterval(-90 * 86_400))

    #expect(try #require(await iterator.next()).isEmpty)
  }

  @Test("recently added items can be scoped to the seven-day cutoff")
  func recentlyAddedItemsUseAddedAtCutoff() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let cutoff = now.addingTimeInterval(-7 * 24 * 60 * 60)
    try seed.item(
      "new-book", seriesName: "Home Series", narratorName: "Home Narrator",
      addedAt: now.addingTimeInterval(-86_400), expandedMetadataFetchedAt: now)
    try seed.item("old-book", addedAt: cutoff.addingTimeInterval(-1))

    var iterator =
      reading
      .observeRecentlyAdded(category: .audiobook, limit: 10, since: cutoff)
      .makeAsyncIterator()
    let items = try #require(await iterator.next())

    #expect(items.map(\.serverItemId) == ["new-book"])
    #expect(items.first?.seriesName == "Home Series")
    #expect(items.first?.narratorName == "Home Narrator")
    #expect(items.first?.expandedMetadataFetchedAt == now)
  }

  @Test("recently added orders by addedAt descending, nulls last, excludes soft-deleted, respects limit")
  func recentlyAddedOrdering() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)

    try seed.item("older", addedAt: Date(timeIntervalSince1970: 1_000))
    try seed.item("newer", addedAt: Date(timeIntervalSince1970: 2_000))
    try seed.item("no-added-at")
    try seed.item("soft-deleted", addedAt: Date(timeIntervalSince1970: 3_000), softDeleted: true)

    var iterator = reading.observeRecentlyAdded(category: nil, limit: 10).makeAsyncIterator()
    let result = try #require(await iterator.next())
    #expect(result.map(\.serverItemId) == ["newer", "older", "no-added-at"])

    var limited = reading.observeRecentlyAdded(category: nil, limit: 1).makeAsyncIterator()
    let limitedResult = try #require(await limited.next())
    #expect(limitedResult.map(\.serverItemId) == ["newer"])
  }

  @Test("recently added filters by category in SQL before the limit is applied")
  func recentlyAddedFiltersByCategoryBeforeLimit() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)

    try seed.item("ebook-1", .ebook, addedAt: Date(timeIntervalSince1970: 500))

    for index in 0..<3 {
      try seed.item("book-\(index)", addedAt: Date(timeIntervalSince1970: 1_000 + Double(index)))
    }

    var iterator = reading.observeRecentlyAdded(category: .ebook, limit: 1).makeAsyncIterator()
    let result = try #require(await iterator.next())
    #expect(result.map(\.serverItemId) == ["ebook-1"])

    var podcastIterator =
      reading.observeRecentlyAdded(category: .podcast, limit: 5).makeAsyncIterator()
    let podcastResult = try #require(await podcastIterator.next())
    #expect(podcastResult.isEmpty)
  }

  @Test("recently added remains item-level when a podcast has episode progress")
  func recentlyAddedPodcastRemainsItemLevel() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)
    let stored = try seed.item(
      "podcast-1", .podcast, title: "Show Title", addedAt: Date(timeIntervalSince1970: 2_000), durationSeconds: 9_000)
    let episodeID = try await seed.episode(of: stored, "episode-1", title: "Episode Title", durationSeconds: 1_200)
    try await seed.progress(stored, episode: episodeID, currentTime: 300, isFinished: false, localSequence: 4)

    var iterator = reading.observeRecentlyAdded(category: .podcast, limit: 10).makeAsyncIterator()
    let result = try #require(await iterator.next())
    let projected = try #require(result.first)

    #expect(projected.title == "Show Title")
    #expect(projected.durationSeconds == 9_000)
    #expect(projected.progressSeconds == 0)
    #expect(projected.episodeID == nil)
    #expect(projected.episodeTitle == nil)
  }

  // MARK: - Downloaded

  @Test("downloaded returns only items whose rollup is complete, ordered by sortTitle")
  func downloadedReturnsOnlyCompletedRollups() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)
    let downloadStore = try DownloadStore(database: seed.database)

    let completedItem = try seed.item("zebra", title: "Zebra", sortTitle: "zebra")
    try seed.completeDownload(downloadStore, completedItem)

    let anotherCompletedItem = try seed.item("apple", title: "Apple", sortTitle: "apple")
    try seed.completeDownload(downloadStore, anotherCompletedItem)

    let partialItem = try seed.item("partial")
    try downloadStore.enqueue(
      accountId: seed.accountId, itemId: partialItem, serverFileIno: "file-partial",
      orderIndex: 0, destinationRelativePath: "partial.mp3", expectedBytes: 100,
      expectedMimeType: "audio/mpeg", fileDurationSeconds: 10)

    try seed.item("not-downloaded")

    var iterator = reading.observeDownloaded(category: nil, limit: 10).makeAsyncIterator()
    let result = try #require(await iterator.next())
    #expect(result.map(\.serverItemId) == ["apple", "zebra"])
  }

  @Test("downloaded includes completed audio or ebook rows for mixed items and pure ebooks")
  func downloadedIncludesAnyCompletedFormatForMixedItems() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)
    let downloadStore = try DownloadStore(database: seed.database)
    let mixedAudioItem = try seed.item("mixed-audio", ebookFormat: "epub")
    try seed.completeDownload(downloadStore, mixedAudioItem)

    let mixedEbookItem = try seed.item("mixed-ebook", ebookFormat: "epub")
    try seed.completeEbookDownload(downloadStore, mixedEbookItem)

    let mixedBothItem = try seed.item("mixed-both", ebookFormat: "epub")
    try seed.completeDownload(downloadStore, mixedBothItem)
    try seed.completeEbookDownload(downloadStore, mixedBothItem)

    let pureEbook = try seed.item("pure-ebook", .ebook)
    try seed.completeEbookDownload(downloadStore, pureEbook)

    var iterator = reading.observeDownloaded(category: nil, limit: 10).makeAsyncIterator()
    let result = try #require(await iterator.next())
    #expect(result.map(\.serverItemId) == ["mixed-audio", "mixed-both", "mixed-ebook", "pure-ebook"])
    #expect(result.allSatisfy { $0.isDownloaded })

    let byID = Dictionary(uniqueKeysWithValues: result.map { ($0.serverItemId, $0) })
    #expect(byID["mixed-audio"]?.audioDownloaded == true)
    #expect(byID["mixed-audio"]?.ebookDownloaded == false)
    #expect(byID["mixed-both"]?.audioDownloaded == true)
    #expect(byID["mixed-both"]?.ebookDownloaded == true)
    #expect(byID["mixed-ebook"]?.audioDownloaded == false)
    #expect(byID["mixed-ebook"]?.ebookDownloaded == true)
  }

  @Test("downloaded re-emits when a download completes")
  func downloadedReemitsWhenADownloadCompletes() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)
    let downloadStore = try DownloadStore(database: seed.database)
    let item = try seed.item("item1")

    let observations = PersistenceObservationCollector(
      reading.observeDownloaded(category: nil, limit: 10))
    #expect(await TestSupport.waitUntil { observations.values.isEmpty == false })
    let initial = try #require(observations.values.first)
    #expect(initial.isEmpty)

    // `completeDownload` is three separate writes (pending -> downloading -> completed), each of
    // which touches the tracked `download` table and so re-emits. Only the last is complete.
    try seed.completeDownload(downloadStore, item)
    let afterComplete = try await HomeReadingFixtures.next(observations) { $0.map(\.serverItemId) == ["item1"] }
    #expect(afterComplete.map(\.serverItemId) == ["item1"])
  }

  @Test("downloaded does not re-emit for a received-byte-only checkpoint")
  func downloadedIgnoresReceivedByteCheckpoints() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)
    let downloadStore = try DownloadStore(database: seed.database)
    let item = try seed.item("item1")
    let download = try downloadStore.enqueue(
      accountId: seed.accountId, itemId: item, serverFileIno: "file-item1",
      orderIndex: 0, destinationRelativePath: "item1.mp3", expectedBytes: 100,
      expectedMimeType: "audio/mpeg", fileDurationSeconds: 10)
    _ = try downloadStore.transition(downloadId: try #require(download.id), to: .downloading)

    let observations = PersistenceObservationCollector(
      reading.observeDownloaded(category: nil, limit: 10))
    #expect(await TestSupport.waitUntil { observations.values.isEmpty == false })
    let initial = try #require(observations.values.first)
    #expect(initial.isEmpty)

    _ = try downloadStore.updateProgress(
      downloadId: try #require(download.id), receivedBytes: 50)

    _ = try downloadStore.complete(
      downloadId: try #require(download.id), finalSizeBytes: 100)
    let next = try await HomeReadingFixtures.next(observations) { $0.map(\.serverItemId) == ["item1"] }
    #expect(next.map(\.serverItemId) == ["item1"])
    // Exactly the empty snapshot and the completed one: a checkpoint that re-emitted the empty
    // snapshot would add a third value.
    #expect(observations.values.map { $0.map(\.serverItemId) } == [[], ["item1"]])
  }

  @Test("downloaded filters by category in SQL before the limit is applied")
  func downloadedFiltersByCategoryBeforeLimit() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)
    let downloadStore = try DownloadStore(database: seed.database)

    let podcastItem = try seed.item("podcast-1", .podcast)
    try seed.completeDownload(downloadStore, podcastItem)

    for index in 0..<3 {
      let book = try seed.item("book-\(index)")
      try seed.completeDownload(downloadStore, book)
    }

    var iterator = reading.observeDownloaded(category: .podcast, limit: 1).makeAsyncIterator()
    let result = try #require(await iterator.next())
    #expect(result.map(\.serverItemId) == ["podcast-1"])
  }

  @Test("downloaded remains item-level for a podcast with a downloaded episode")
  func downloadedPodcastRemainsItemLevel() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)
    let downloadStore = try DownloadStore(database: seed.database)
    let stored = try seed.item("podcast-1", .podcast, title: "Show Title")
    let episodeID = try await seed.episode(of: stored, "episode-1", title: "Episode Title", durationSeconds: 1_200)
    try HomeReadingFixtures.completeEpisodeDownload(
      downloadStore, accountId: seed.accountId, itemId: stored, episodeId: episodeID)
    // Both a legacy item-level row and an episode-scoped row exist, with different positions. The
    // Downloaded join must decorate the show with the item-level one (only Continue Listening is
    // episode-aware), and must project exactly one row for the show.
    try await seed.progress(stored, currentTime: 120, isFinished: false, localSequence: 2)
    try await seed.progress(stored, episode: episodeID, currentTime: 300, isFinished: true, localSequence: 4)

    var iterator = reading.observeDownloaded(category: .podcast, limit: 10).makeAsyncIterator()
    let result = try #require(await iterator.next())
    let projected = try #require(result.first)

    #expect(result.count == 1)
    #expect(projected.title == "Show Title")
    #expect(projected.progressSeconds == 120)
    #expect(projected.isFinished == false)
    #expect(projected.episodeID == nil)
    #expect(projected.episodeTitle == nil)
  }

  // MARK: - Derivation parity

  /// `ItemCategoryPredicate` is the identity predicate used by Continue Listening and Continue
  /// Series. The ebook filter has different membership semantics, so this test runs
  /// the strict SQL directly and keeps its parity pin separate from the filter-surface tests.
  @Test("the strict SQL category predicate selects exactly what ItemMediaCategory.derive returns")
  func sqlCategoryPredicateMatchesDeriveAcrossTheSignalMatrix() async throws {
    let seed = try await ReadingSeed.make()
    let reading = DefaultHomeReading(database: seed.database)

    // (id, mediaKind, numAudioFiles, ebookFormat): every row of `derive`'s documented matrix,
    // including the ones no per-section test exercises: audio-plus-ebook, nil-vs-zero audio files,
    // empty-string format, and a podcast carrying book-shaped signals.
    let matrix: [(String, String, Int?, String?)] = [
      ("audio-only", "book", 3, nil),
      ("audio-and-ebook", "book", 3, "epub"),
      ("ebook-zero-audio", "book", 0, "epub"),
      ("ebook-nil-audio", "book", nil, "epub"),
      ("no-signals", "book", nil, nil),
      ("zero-audio-no-format", "book", 0, nil),
      ("empty-format", "book", 0, ""),
      ("podcast-plain", "podcast", nil, nil),
      ("podcast-with-book-signals", "podcast", 3, "epub"),
    ]

    for (index, row) in matrix.enumerated() {
      let (serverItemId, mediaKind, numAudioFiles, ebookFormat) = row
      _ = try seed.items.upsert(
        ItemRecord(
          accountId: seed.accountId, libraryId: seed.libraryId, serverItemId: serverItemId,
          mediaKind: mediaKind, title: serverItemId, sortTitle: serverItemId,
          addedAt: Date(timeIntervalSince1970: TimeInterval(index)), numAudioFiles: numAudioFiles,
          ebookFormat: ebookFormat))
    }

    for category in ItemMediaCategory.allCases {
      let expected = Set(
        matrix
          .filter {
            ItemMediaCategory.derive(
              mediaKind: $0.1, numAudioFiles: $0.2, ebookFormat: $0.3) == category
          }
          .map(\.0))

      let selected = try seed.database.read { db in
        try String.fetchAll(
          db,
          sql: """
            SELECT item.serverItemId FROM item
            WHERE \(ItemCategoryPredicate.sql(category))
            ORDER BY item.serverItemId
            """,
          arguments: [])
      }
      #expect(
        Set(selected) == expected,
        "SQL predicate and derive disagree for \(category.rawValue)")
    }

    // The unfiltered query is the union: no row is lost or double-counted by the predicates.
    var allIterator = reading.observeRecentlyAdded(category: nil, limit: matrix.count)
      .makeAsyncIterator()
    let all = try #require(await allIterator.next())
    #expect(Set(all.map(\.serverItemId)) == Set(matrix.map(\.0)))
  }

  @Test("Home discovery shelves exclude opted-out libraries while downloads remain retained")
  func homeDiscoveryShelvesExcludeOptedOutLibraries() async throws {
    let database = try AppDatabase.inMemory()
    let reading = DefaultHomeReading(database: database)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let downloadStore = try DownloadStore(database: database)
    let (accountId, _, _, excludedContinueId) = try await database.writeAsync {
      db -> (Int64, Int64, Int64, Int64) in
      var account = AccountRecord(
        clientUUID: UUID().uuidString, serverBaseURL: "https://example.com",
        serverUserId: "user", serverVersion: "2.35.1")
      try account.insert(db)
      var included = LibraryRecord(
        accountId: account.id!, serverLibraryId: "included", mediaType: "book", name: "Included")
      try included.insert(db)
      var excluded = LibraryRecord(
        accountId: account.id!, serverLibraryId: "excluded", mediaType: "book", name: "Excluded",
        isIncluded: false)
      try excluded.insert(db)

      var includedRecent = HomeReadingFixtures.audiobook(
        accountId: account.id!, libraryId: included.id!, serverItemId: "included-recent")
      includedRecent.addedAt = now
      try includedRecent.insert(db)
      var excludedRecent = HomeReadingFixtures.audiobook(
        accountId: account.id!, libraryId: excluded.id!, serverItemId: "excluded-recent")
      excludedRecent.addedAt = now
      try excludedRecent.insert(db)
      var excludedContinue = HomeReadingFixtures.audiobook(
        accountId: account.id!, libraryId: excluded.id!, serverItemId: "excluded-continue")
      try excludedContinue.insert(db)
      var excludedReading = HomeReadingFixtures.ebook(
        accountId: account.id!, libraryId: excluded.id!, serverItemId: "excluded-reading")
      try excludedReading.insert(db)

      var includedOne = HomeReadingFixtures.audiobook(
        accountId: account.id!, libraryId: included.id!, serverItemId: "included-series-1")
      includedOne.seriesName = "Included Saga #1"
      try includedOne.insert(db)
      var includedTwo = HomeReadingFixtures.audiobook(
        accountId: account.id!, libraryId: included.id!, serverItemId: "included-series-2")
      includedTwo.seriesName = "Included Saga #2"
      try includedTwo.insert(db)
      var excludedOne = HomeReadingFixtures.audiobook(
        accountId: account.id!, libraryId: excluded.id!, serverItemId: "excluded-series-1")
      excludedOne.seriesName = "Excluded Saga #1"
      try excludedOne.insert(db)
      var excludedTwo = HomeReadingFixtures.audiobook(
        accountId: account.id!, libraryId: excluded.id!, serverItemId: "excluded-series-2")
      excludedTwo.seriesName = "Excluded Saga #2"
      try excludedTwo.insert(db)

      var includedShow = HomeReadingFixtures.podcast(
        accountId: account.id!, libraryId: included.id!, serverItemId: "included-show")
      try includedShow.insert(db)
      var excludedShow = HomeReadingFixtures.podcast(
        accountId: account.id!, libraryId: excluded.id!, serverItemId: "excluded-show")
      try excludedShow.insert(db)
      var includedEpisode = PodcastEpisodeRecord(
        accountId: account.id!, itemId: includedShow.id!, serverEpisodeId: "included-episode",
        title: "Included Episode", publishedAt: now, lastSeenGeneration: 1)
      try includedEpisode.insert(db)
      var excludedEpisode = PodcastEpisodeRecord(
        accountId: account.id!, itemId: excludedShow.id!, serverEpisodeId: "excluded-episode",
        title: "Excluded Episode", publishedAt: now, lastSeenGeneration: 1)
      try excludedEpisode.insert(db)

      for item in [includedOne, excludedOne] {
        var progress = MediaProgressRecord(
          accountId: account.id!, itemId: item.id!, currentTime: 100, isFinished: true,
          localSequence: 1, origin: .local, originKey: "test")
        try progress.insert(db)
      }
      var retainedProgress = MediaProgressRecord(
        accountId: account.id!, itemId: excludedContinue.id!, currentTime: 20, isFinished: false,
        localSequence: 2, origin: .local, originKey: "test")
      try retainedProgress.insert(db)
      var excludedReadingProgress = MediaProgressRecord(
        accountId: account.id!, itemId: excludedReading.id!, currentTime: 0, isFinished: false,
        localSequence: 3, origin: .local, originKey: "test", ebookProgress: 0.2)
      try excludedReadingProgress.insert(db)
      return (account.id!, included.id!, excluded.id!, excludedContinue.id!)
    }
    try HomeReadingFixtures.completeDownload(
      downloadStore, accountId: accountId, itemId: excludedContinueId)

    var recent = reading.observeRecentlyAdded(category: nil, limit: 10).makeAsyncIterator()
    let recentIDs = try #require(await recent.next()).map(\.serverItemId)
    #expect(recentIDs.contains("included-recent"))
    #expect(recentIDs.contains("excluded-recent") == false)
    var series = reading.observeContinueSeries(category: nil, limit: 10).makeAsyncIterator()
    #expect(try #require(await series.next()).map(\.serverItemId) == ["included-series-2"])
    var episodes = reading.observeNewPodcastEpisodes(cutoff: { now.addingTimeInterval(-1) }, limit: 10)
      .makeAsyncIterator()
    #expect(try #require(await episodes.next()).map(\.episodeID) == ["included-episode"])
    var continueListening = reading.observeContinueListening(category: nil, limit: 10).makeAsyncIterator()
    #expect(try #require(await continueListening.next()).map(\.serverItemId).contains("excluded-continue") == false)
    var continueReading = reading.observeContinueReading(category: nil, limit: 10).makeAsyncIterator()
    #expect(try #require(await continueReading.next()).map(\.serverItemId).contains("excluded-reading") == false)
    var downloaded = reading.observeDownloaded(category: nil, limit: 10).makeAsyncIterator()
    #expect(try #require(await downloaded.next()).map(\.serverItemId) == ["excluded-continue"])
  }

}
