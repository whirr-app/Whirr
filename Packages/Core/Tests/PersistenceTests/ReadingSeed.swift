import Foundation
import GRDB

@testable import Persistence

/// Seeds the account, libraries, items, episodes, progress and downloads that the Home and Search
/// reading suites read back. It hides only the plumbing (the DAO, the `#require(id)` unwrapping and
/// the record initialisers); every value an assertion depends on is still a call argument.
struct ReadingSeed {
  let database: AppDatabase
  let accountId: Int64
  /// The row id of the library `make` created; the default `in:` of `item`.
  let libraryId: Int64
  let items: ItemDAO

  /// What a seeded item looks like before its own arguments are applied.
  enum Kind {
    /// An audiobook: three audio files.
    case audiobook
    /// A document-only book: no audio files and an `epub` format.
    case ebook
    case podcast
    /// A book carrying only the signals the call gives it: no audio-file count and no ebook format.
    case book
  }

  /// A fresh in-memory database holding one account and one library named `serverLibraryId`.
  static func make(
    library serverLibraryId: String = "lib1", onlyShowLaterBooksInContinueSeries: Bool = false
  ) async throws -> ReadingSeed {
    let database = try AppDatabase.inMemory()
    let (accountId, libraryId) = try await database.writeAsync { db in
      var account = AccountRecord(
        clientUUID: UUID().uuidString, serverBaseURL: "https://example.com",
        serverUserId: "user-1", serverVersion: "2.35.1")
      try account.insert(db)
      var library = LibraryRecord(
        accountId: account.id!, serverLibraryId: serverLibraryId, mediaType: "book",
        name: serverLibraryId,
        onlyShowLaterBooksInContinueSeries: onlyShowLaterBooksInContinueSeries)
      try library.insert(db)
      return (account.id!, library.id!)
    }
    return ReadingSeed(
      database: database, accountId: accountId, libraryId: libraryId,
      items: ItemDAO(database: database))
  }

  /// A further library on the same account; returns its row id.
  func library(_ serverLibraryId: String) async throws -> Int64 {
    let accountId = accountId
    return try await database.writeAsync { db in
      var library = LibraryRecord(
        accountId: accountId, serverLibraryId: serverLibraryId, mediaType: "book",
        name: serverLibraryId)
      try library.insert(db)
      return library.id!
    }
  }

  /// Upserts an item and returns its row id. `title` and `sortTitle` default to `serverItemId`.
  /// `numAudioFiles` and `ebookFormat` override what `kind` implies.
  @discardableResult
  func item(
    _ serverItemId: String, _ kind: Kind = .audiobook, title: String? = nil, author: String? = nil,
    seriesName: String? = nil, narratorName: String? = nil, numAudioFiles: Int? = nil,
    ebookFormat: String? = nil, addedAt: Date? = nil, durationSeconds: Double? = nil,
    serverUpdatedAt: Date? = nil, sortTitle: String? = nil,
    expandedMetadataFetchedAt: Date? = nil, softDeleted: Bool = false, in library: Int64? = nil
  ) throws -> Int64 {
    let defaults: (mediaKind: String, audioFiles: Int?, format: String?)
    switch kind {
    case .audiobook: defaults = ("book", 3, nil)
    case .ebook: defaults = ("book", 0, "epub")
    case .podcast: defaults = ("podcast", nil, nil)
    case .book: defaults = ("book", nil, nil)
    }
    let record = ItemRecord(
      accountId: accountId, libraryId: library ?? libraryId, serverItemId: serverItemId,
      mediaKind: defaults.mediaKind, title: title ?? serverItemId,
      sortTitle: sortTitle ?? serverItemId, author: author, durationSeconds: durationSeconds,
      addedAt: addedAt, numAudioFiles: numAudioFiles ?? defaults.audioFiles,
      ebookFormat: ebookFormat ?? defaults.format, seriesName: seriesName,
      narratorName: narratorName, expandedMetadataFetchedAt: expandedMetadataFetchedAt,
      serverUpdatedAt: serverUpdatedAt, softDeleted: softDeleted)
    return try items.upsert(record).id!
  }

  /// Inserts an episode of `show` and returns its row id.
  @discardableResult
  func episode(
    of show: Int64, _ serverEpisodeId: String, title: String, subtitle: String? = nil,
    episodeDescription: String? = nil, durationSeconds: Double? = nil, publishedAt: Date? = nil,
    softDeleted: Bool = false
  ) async throws -> Int64 {
    let accountId = accountId
    return try await database.writeAsync { db in
      var episode = PodcastEpisodeRecord(
        accountId: accountId, itemId: show, serverEpisodeId: serverEpisodeId, title: title,
        subtitle: subtitle, episodeDescription: episodeDescription,
        durationSeconds: durationSeconds, publishedAt: publishedAt, lastSeenGeneration: 1,
        softDeleted: softDeleted)
      try episode.insert(db)
      return episode.id!
    }
  }

  /// Writes the item's progress, or an episode's when `episode` is given. An item's row is
  /// updated in place when it already exists. `lastActivityAt` defaults to a stamp derived from
  /// `localSequence`, so a higher sequence also means "listened to later".
  func progress(
    _ itemId: Int64, episode: Int64? = nil, currentTime: Double, ebookProgress: Double? = nil,
    isFinished: Bool, localSequence: Int64 = 1, serverUpdatedAt: Date? = nil,
    lastActivityAt: Date? = nil
  ) async throws {
    if let episode {
      try await HomeReadingFixtures.writeEpisodeProgress(
        database, accountId: accountId, itemId: itemId, episodeId: episode,
        currentTime: currentTime, isFinished: isFinished, localSequence: localSequence,
        lastActivityAt: lastActivityAt)
    } else {
      try await HomeReadingFixtures.writeProgress(
        database, accountId: accountId, itemId: itemId, currentTime: currentTime,
        ebookProgress: ebookProgress, isFinished: isFinished, localSequence: localSequence,
        serverUpdatedAt: serverUpdatedAt, lastActivityAt: lastActivityAt)
    }
  }

  func completeDownload(_ store: DownloadStore, _ itemId: Int64) throws {
    try HomeReadingFixtures.completeDownload(store, accountId: accountId, itemId: itemId)
  }

  func completeEbookDownload(_ store: DownloadStore, _ itemId: Int64) throws {
    try HomeReadingFixtures.completeEbookDownload(store, accountId: accountId, itemId: itemId)
  }

  /// Inserts a download row in `state` for the item, or for one of its episodes.
  func download(_ itemId: Int64, episode: Int64? = nil, state: DownloadState) async throws {
    let accountId = accountId
    try await database.writeAsync { db in
      var download = DownloadRecord(
        accountId: accountId, itemId: itemId, podcastEpisodeId: episode,
        serverFileIno: UUID().uuidString, orderIndex: 0,
        destinationRelativePath: "downloads/\(UUID().uuidString)", expectedBytes: 100,
        expectedMimeType: "audio/mp4", fileDurationSeconds: 60,
        receivedBytes: state == .completed ? 100 : 0, state: state)
      try download.insert(db)
    }
  }
}
