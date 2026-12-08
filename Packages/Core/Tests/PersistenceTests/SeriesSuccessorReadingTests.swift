import Foundation
import GRDB
import TestSupport
import Testing

@testable import Persistence

/// The one-shot "next book after this one" read that the Up Next suggestion and the series
/// download share. Unlike Continue Series it is anchored on a base book and only ever looks later.
@Suite struct SeriesSuccessorReadingTests {

  // MARK: - Ordering

  @Test("the immediate successor is returned")
  func immediateSuccessor() async throws {
    let context = try await Context.make()
    try context.book("s-1", series: "S #1")
    try context.book("s-2", series: "S #2")
    try context.book("s-3", series: "S #3")

    #expect(try await context.successorID(after: "s-1") == "s-2")
  }

  @Test("a missing number is not a gap")
  func missingNumberIsNotAGap() async throws {
    let context = try await Context.make()
    try context.book("s-2", series: "S #2")
    try context.book("s-4", series: "S #4")

    #expect(try await context.successorID(after: "s-2") == "s-4")
  }

  @Test("a fractional sequence sits between its neighbours")
  func fractionalSequence() async throws {
    let context = try await Context.make()
    try context.book("s-1", series: "S #1")
    try context.book("s-1.5", series: "S #1.5")
    try context.book("s-2", series: "S #2")

    #expect(try await context.successorID(after: "s-1") == "s-1.5")
  }

  @Test("a non-numeric base counts as zero, as on the server")
  func nonNumericBaseCountsAsZero() async throws {
    let context = try await Context.make()
    try context.book("prologue", series: "S #Prologue")
    try context.book("s-1", series: "S #1")

    #expect(try await context.successorID(after: "prologue") == "s-1")
  }

  @Test("a non-numeric later book is never strictly later than book zero")
  func nonNumericBookIsNeverLater() async throws {
    let context = try await Context.make()
    try context.book("s-0", series: "S #0")
    try context.book("novella", series: "S #Novella")

    #expect(try await context.successorID(after: "s-0") == nil)
  }

  @Test("a base without a sequence has no successor")
  func baseWithoutSequence() async throws {
    let context = try await Context.make()
    try context.book("loose", series: "S")
    try context.book("s-1", series: "S #1")

    #expect(try await context.successorID(after: "loose") == nil)
  }

  @Test("never an earlier book, even an unread one")
  func neverEarlier() async throws {
    let context = try await Context.make()
    try context.book("s-1", series: "S #1")
    try context.book("s-5", series: "S #5")

    #expect(try await context.successorID(after: "s-5") == nil)
  }

  // MARK: - Progress

  @Test("finished books in between are skipped")
  func finishedBooksAreSkipped() async throws {
    let context = try await Context.make()
    try context.book("s-3", series: "S #3")
    let four = try context.book("s-4", series: "S #4")
    try context.book("s-5", series: "S #5")
    try await context.progress(four, currentTime: 100, finished: true)

    #expect(try await context.successorID(after: "s-3") == "s-5")
  }

  @Test("an in-progress successor is returned")
  func inProgressSuccessor() async throws {
    let context = try await Context.make()
    try context.book("s-3", series: "S #3")
    let four = try context.book("s-4", series: "S #4")
    try await context.progress(four, currentTime: 600, finished: false)

    #expect(try await context.successorID(after: "s-3") == "s-4")
  }

  @Test("the base is excluded although its progress is still unfinished")
  func baseExcludedById() async throws {
    let context = try await Context.make()
    let base = try context.book("s-1", series: "S #1")
    try context.book("s-1-dup", series: "S #1")
    try await context.progress(base, currentTime: 900, finished: false)

    #expect(try await context.successorID(after: "s-1") == nil)
  }

  // MARK: - Audio

  @Test("an ebook-only successor ends the search rather than being skipped")
  func ebookOnlySuccessorEndsSearch() async throws {
    let context = try await Context.make()
    try context.book("s-1", series: "S #1")
    try context.book("s-2", series: "S #2", audioFiles: 0, ebookFormat: "epub")
    try context.book("s-3", series: "S #3")

    #expect(try await context.successorID(after: "s-1") == nil)
  }

  @Test("a successor whose audio count is unknown ends the search")
  func unknownAudioCountEndsSearch() async throws {
    let context = try await Context.make()
    try context.book("s-1", series: "S #1")
    try context.book("s-2", series: "S #2", audioFiles: nil)

    #expect(try await context.successorID(after: "s-1") == nil)
  }

  @Test("a base without audio has no successor")
  func baseWithoutAudio() async throws {
    let context = try await Context.make()
    try context.book("s-1", series: "S #1", audioFiles: 0, ebookFormat: "epub")
    try context.book("s-2", series: "S #2")

    #expect(try await context.successorID(after: "s-1") == nil)
  }

  @Test("podcasts are never candidates")
  func podcastsIgnored() async throws {
    let context = try await Context.make()
    try context.book("s-1", series: "S #1")
    var podcast = HomeReadingFixtures.podcast(
      accountId: context.accountId, libraryId: context.libraryId, serverItemId: "pod")
    podcast.seriesName = "S #2"
    podcast.numAudioFiles = 1
    _ = try context.itemDAO.upsert(podcast)

    #expect(try await context.successorID(after: "s-1") == nil)
  }

  // MARK: - Scope

  @Test("another library's book is ignored")
  func otherLibraryIgnored() async throws {
    let context = try await Context.make()
    let otherLibraryId = try await context.database.writeAsync { db -> Int64 in
      var library = LibraryRecord(
        accountId: context.accountId, serverLibraryId: "lib2", mediaType: "book", name: "Other")
      try library.insert(db)
      return library.id!
    }
    try context.book("s-1", series: "S #1")
    try context.book("other-2", series: "S #2", libraryId: otherLibraryId)

    #expect(try await context.successorID(after: "s-1") == nil)
  }

  @Test("two series that agree name the successor")
  func twoSeriesAgree() async throws {
    let context = try await Context.make()
    try context.book("b-5", series: "Big #5, Small #2")
    try context.book("b-6", series: "Big #6, Small #3")

    #expect(try await context.successorID(after: "b-5") == "b-6")
  }

  @Test("two series that disagree give no successor")
  func twoSeriesDisagree() async throws {
    let context = try await Context.make()
    try context.book("b-5", series: "Big #5, Small #2")
    try context.book("b-6", series: "Big #6")
    try context.book("s-3", series: "Small #3")

    #expect(try await context.successorID(after: "b-5") == nil)
  }

  @Test("a series hidden from Continue Series has no successor")
  func hiddenSeries() async throws {
    let context = try await Context.make()
    try context.book("s-1", series: "Hidden #1")
    try context.book("s-2", series: "Hidden #2")
    try await AuthorSeriesEntityStore(database: context.database).replaceSnapshot(
      accountID: context.accountId, libraryID: "lib1",
      entries: [AuthorSeriesSnapshotEntry(kind: .series, entityID: "hidden-id", name: "Hidden")])
    try await HiddenContinueSeriesStore(database: context.database).replace(
      accountId: context.accountId, serverSeriesIDs: ["hidden-id"])

    #expect(try await context.successorID(after: "s-1") == nil)
  }

  @Test("an unknown base item has no successor")
  func unknownBase() async throws {
    let context = try await Context.make()
    try context.book("s-2", series: "S #2")

    #expect(try await context.successorID(after: "missing") == nil)
  }

  // MARK: - Projection

  @Test("the successor carries its title, matching series entry and audio download state")
  func projection() async throws {
    let context = try await Context.make()
    try context.book("s-1", series: "Other #9, S #1")
    let next = try context.book("s-2", series: "Other #10, S #2", title: "The Second")
    try HomeReadingFixtures.completeDownload(
      DownloadStore(database: context.database), accountId: context.accountId, itemId: next)

    let successor = try #require(
      try await DefaultSeriesSuccessorReading(database: context.database)
        .successor(afterItem: "s-1"))
    #expect(successor.serverItemId == "s-2")
    #expect(successor.title == "The Second")
    #expect(successor.seriesLabel == "Other #10")
    #expect(successor.isAudioDownloaded)
  }
}

// MARK: - Fixtures

private struct Context {
  let database: AppDatabase
  let itemDAO: ItemDAO
  let accountId: Int64
  let libraryId: Int64

  static func make() async throws -> Context {
    let database = try AppDatabase.inMemory()
    let (accountId, libraryId) = try await HomeReadingFixtures.seedAccountAndLibrary(
      database, serverLibraryId: "lib1")
    return Context(
      database: database, itemDAO: ItemDAO(database: database), accountId: accountId,
      libraryId: libraryId)
  }

  @discardableResult
  func book(
    _ serverItemId: String, series: String, title: String? = nil, audioFiles: Int? = 3,
    ebookFormat: String? = nil, libraryId: Int64? = nil
  ) throws -> Int64 {
    var item = HomeReadingFixtures.audiobook(
      accountId: accountId, libraryId: libraryId ?? self.libraryId, serverItemId: serverItemId)
    item.seriesName = series
    item.numAudioFiles = audioFiles
    item.ebookFormat = ebookFormat
    item.durationSeconds = 36_000
    if let title { item.title = title }
    return try #require(try itemDAO.upsert(item).id)
  }

  func progress(_ itemId: Int64, currentTime: Double, finished: Bool) async throws {
    try await HomeReadingFixtures.writeProgress(
      database, accountId: accountId, itemId: itemId, currentTime: currentTime,
      isFinished: finished, localSequence: 1)
  }

  func successorID(after baseItemID: String) async throws -> String? {
    try await DefaultSeriesSuccessorReading(database: database)
      .successor(afterItem: baseItemID)?.serverItemId
  }
}
