import Foundation
import GRDB
import TestSupport
import Testing

@testable import Persistence

struct RecentlyFinishedTests {
  @Test func onlyAnAcceptedFinishCanChangeTheDate() async throws {
    let db = try AppDatabase.inMemory()
    let (account, library) = try await HomeReadingFixtures.seedAccountAndLibrary(db, serverLibraryId: "books")
    let item = try await PersistenceFixtures.insertItem(db, accountId: account, libraryId: library)
    let dao = MediaProgressDAO(database: db)
    let id = MediaProgressIdentity.item(itemId: item)
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    func date() throws -> Date? {
      try db.read { try MediaProgressRecord.fetchOne($0)?.finishedAt }
    }
    func pull(_ finish: MediaProgressResolution, _ time: Date?) async throws {
      try await dao.applyPulledCompositeProgressAsync(
        accountId: account,
        resolutions: [
          .init(
            identity: id, currentTime: 100, isFinished: true, ebookProgress: nil, ebookLocation: nil,
            hideFromContinueListening: false, finishedAt: time, serverUpdatedAt: now, serverProgressId: nil,
            resolution: .init(
              audioPosition: .applyServer, ebookPosition: .keepLocal,
              sharedFinish: finish, continueListeningVisibility: .keepLocal))
        ], conflicts: [])
    }
    try await pull(.applyServer, nil)
    #expect(try date() == nil)
    try await pull(.applyServer, now)
    try await pull(.applyServer, .distantFuture)
    #expect(try date() == now)
    try await pull(.keepLocal, now.addingTimeInterval(-100))
    try await pull(.applyServer, nil)
    #expect(try date() == now)
    let earlier = now.addingTimeInterval(-3600)
    try await dao.applyPulledCompositeProgressAsync(
      accountId: account, resolutions: [],
      conflicts: [
        .init(
          identity: id, serverCurrentTime: 0, serverIsFinished: true, finishedAt: earlier,
          serverUpdatedAt: now, detectedAt: now)
      ])
    #expect(try date() == now)
    let conflict = try #require(try dao.fetchOpenConflicts(accountId: account).first?.id)
    try dao.resolveConflictTakingServer(conflictId: conflict)
    #expect(try date() == earlier)
  }

  /// A stored server time differs from the one the next pull decodes by up to a rounding step.
  @Test(arguments: [-1, 0, 1]) func aRepeatedPullFillsAMissingFinishDate(roundingSteps: Int) async throws {
    let db = try AppDatabase.inMemory()
    let (account, library) = try await HomeReadingFixtures.seedAccountAndLibrary(db, serverLibraryId: "books")
    let item = try await PersistenceFixtures.insertItem(db, accountId: account, libraryId: library)
    let dao = MediaProgressDAO(database: db)
    let finished = Date(timeIntervalSince1970: 1_700_000_000)
    func pull(_ finish: MediaProgressResolution, finishedAt: Date?, stamp: Date) async throws {
      try await dao.applyPulledCompositeProgressAsync(
        accountId: account,
        resolutions: [
          .init(
            identity: .item(itemId: item), currentTime: 100, isFinished: true, ebookProgress: nil,
            ebookLocation: nil, hideFromContinueListening: false, finishedAt: finishedAt,
            serverUpdatedAt: stamp, serverProgressId: "row",
            resolution: .init(
              audioPosition: .keepLocal, ebookPosition: .keepLocal, sharedFinish: finish,
              continueListeningVisibility: .applyServer))
        ], conflicts: [])
    }
    try await pull(.applyServer, finishedAt: nil, stamp: finished)
    let stored = try #require(try db.read { try MediaProgressRecord.fetchOne($0)?.serverUpdatedAt })
    let ulp = stored.timeIntervalSinceReferenceDate.ulp
    try await pull(.keepLocal, finishedAt: finished, stamp: stored.addingTimeInterval(Double(roundingSteps) * ulp))
    #expect(try db.read { try MediaProgressRecord.fetchOne($0)?.finishedAt } == finished)
  }

  @Test func balanceBeforeLimitingAndRespectVisibility() async throws {
    let db = try AppDatabase.inMemory()
    let (account, library) = try await HomeReadingFixtures.seedAccountAndLibrary(db, serverLibraryId: "library")
    let show = try await PersistenceFixtures.insertItem(
      db, accountId: account, libraryId: library, mediaKind: "podcast")
    let dao = MediaProgressDAO(database: db)
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    for index in 0..<100 {
      let episode = try await PersistenceFixtures.insertEpisode(
        db, accountId: account, itemId: show, serverEpisodeId: "ep-\(index)")
      try await dao.writeLocalAsync(
        accountId: account, identity: .episode(itemId: show, podcastEpisodeId: episode),
        field: .audio(currentTime: 24, isFinished: true), originKey: "test", now: now)
    }
    for index in 0..<6 {
      let book = try await PersistenceFixtures.insertItem(
        db, accountId: account, libraryId: library,
        serverItemId: "book-\(index)", numAudioFiles: 1, ebookFormat: "epub")
      try await dao.writeLocalAsync(
        accountId: account, identity: .item(itemId: book),
        field: .audio(currentTime: 24, isFinished: true), originKey: "test", now: now.addingTimeInterval(-100))
    }
    func read(_ filter: ItemMediaCategory? = nil, limit: Int? = nil, offset: Double = 0) throws -> [SavedShelfItem] {
      try db.read {
        try DefaultSavedShelfReading.finished(
          $0, account: account, filter: filter,
          includeRSS: false, limit: limit, now: now.addingTimeInterval(offset))
      }
    }
    let preview = try read()
    #expect(preview.count == 8)
    #expect(preview.prefix(3).allSatisfy { $0.episode != nil })
    #expect(preview.suffix(5).allSatisfy { $0.itemSummary != nil })
    #expect(try read(.ebook).count == 6)
    #expect(try read(.audiobook).count == 6)
    #expect(try read(.podcast).count == 8)
    #expect(try read(limit: 200).count == 106)
    #expect(try read(offset: 720 * 3600).isEmpty)
    #expect(try read(offset: -1).count == 6)
    try db.write { try $0.execute(sql: "UPDATE library SET isIncluded = 0") }
    #expect(try read().isEmpty)
  }

  @Test func localTransitionsPreserveTheOriginalDateUntilReset() async throws {
    let db = try AppDatabase.inMemory()
    let (account, library) = try await HomeReadingFixtures.seedAccountAndLibrary(db, serverLibraryId: "books")
    let item = try await PersistenceFixtures.insertItem(db, accountId: account, libraryId: library)
    let dao = MediaProgressDAO(database: db)
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    func update(_ done: Bool, _ offset: Double) async throws -> Date? {
      try await dao.writeLocalAsync(
        accountId: account, identity: .item(itemId: item),
        field: .audio(currentTime: 24, isFinished: done), originKey: "test", now: now.addingTimeInterval(offset))
      return try db.read { try Date.fetchOne($0, sql: "SELECT finishedAt FROM mediaProgress") }
    }
    #expect(try await update(true, 0) == now)
    #expect(try await update(true, 20) == now)
    #expect(try await update(false, 30) == nil)
    #expect(try await update(true, 40) == now.addingTimeInterval(40))
  }

  /// Standalone mode has no server account; its followed shows still have finishes to list.
  @Test func standaloneReaderListsFinishedFollowedEpisodes() async throws {
    let db = try AppDatabase.inMemory()
    let finishedAt = Date().addingTimeInterval(-3600)
    try await db.writeAsync { db in
      var feed = RSSFeedRecord(
        feedURL: "https://a.example/feed.xml", title: "A Show", author: "An Author", subscribedAt: Date(),
        refreshGeneration: 1)
      try feed.insert(db)
      for (index, finished) in [true, false].enumerated() {
        var episode = RSSEpisodeRecord(
          feedId: feed.id!, identityKey: "guid:\(index)", guid: "\(index)", title: "Episode \(index)",
          synopsis: nil, enclosureURL: "https://media.example/\(index).mp3",
          enclosureType: "audio/mpeg", declaredBytes: nil, publishedAt: nil, durationSeconds: 600,
          seasonNumber: nil, episodeNumber: nil, lastSeenGeneration: 1)
        try episode.insert(db)
        try db.execute(
          sql: """
            INSERT INTO rssEpisodeState (episodeId, position, finished, localSequence, updatedAt, finishedAt)
            VALUES (?, 100, ?, 1, ?, ?)
            """,
          arguments: [episode.id!, finished, finishedAt, finished ? finishedAt : nil])
      }
    }
    let reader = DefaultSavedShelfReading(database: db)
    var shelf = reader.observeFinished(filter: .podcast, includeRSS: true, limit: nil).makeAsyncIterator()
    let entries = try #require(await shelf.next())
    #expect(entries.map(\.episode?.title) == ["Episode 0"])
    var hidden = reader.observeFinished(filter: .podcast, includeRSS: false, limit: nil).makeAsyncIterator()
    #expect(await hidden.next() == [])
  }
}
