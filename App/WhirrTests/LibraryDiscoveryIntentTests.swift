import ABSApi
import AppIntents
import AppModel
import CoreSpotlight
import Foundation
import Persistence
import Testing
import UIKit

@testable import Whirr

@MainActor @Suite struct LibraryDiscoveryIntentTests {
  @Test func attributesKeepOnlyPublicMetadata() async throws {
    guard #available(iOS 27.0, *) else { return }
    let row = SpotlightLibraryEntry(
      kind: .book, title: "The Waves", itemID: "b", libraryID: "lib", author: "Virginia Woolf")
    let item = try #require(await LibraryIndexWriter.item(row, domain: "sample.books"))
    #expect(item.domainIdentifier == "sample.books")
    #expect(item.attributeSet.title == "The Waves")
    #expect(item.attributeSet.contentDescription == "Audiobook · Virginia Woolf")
    #expect(item.attributeSet.contentURL == nil)
    #expect(item.expirationDate > Date().addingTimeInterval(365 * 86400))
    #expect(WhirrAppShortcuts.appShortcuts.count == 9)
  }
  @Test func ebooksAreIndexedAsEbooksAndNeverAsAudiobooks() async throws {
    guard #available(iOS 27.0, *) else { return }
    let row = SpotlightLibraryEntry(
      kind: .ebook, title: "Black Wave", itemID: "e", libraryID: "lib", author: "Kim Ghattas")
    let item = try #require(await LibraryIndexWriter.item(row, domain: "sample.books"))
    #expect(item.uniqueIdentifier == LibraryEntityID.ebook("e").rawValue)
    #expect(item.attributeSet.title == "Black Wave")
    #expect(item.attributeSet.contentDescription == "eBook · Kim Ghattas")
    #expect(BookEntity(row) == nil)
    #expect(EbookEntity(row)?.author == "Kim Ghattas")
  }

  @Test func rssIdentityNeverPassesAnEnclosureToTheIndex() async throws {
    guard #available(iOS 27.0, *) else { return }
    let feed = String(repeating: "a", count: 64)
    let digest = String(repeating: "d", count: 64)
    let row = SpotlightLibraryEntry(
      kind: .episode, title: "A walk", itemID: "rss:4", episodeID: "https://private.test/token", feedFingerprint: feed,
      episodeDigest: digest, showTitle: "Outdoors")
    let item = try #require(await LibraryIndexWriter.item(row, domain: "sample.personal"))
    #expect(!item.uniqueIdentifier.contains("private.test"))
    #expect(item.attributeSet.contentDescription == "Episode · Outdoors")
    #expect(item.attributeSet.thumbnailURL == nil)
    #expect(item.attributeSet.contentURL == nil)
  }

  @Test func sameNamedResultsSayWhatTheyAre() {
    guard #available(iOS 27.0, *) else { return }
    func label(_ kind: SpotlightLibraryEntry.Kind, author: String? = nil, books: Int? = nil) -> String {
      LibraryResultLabel.text(
        for: SpotlightLibraryEntry(
          kind: kind, title: "Ringworld", itemID: "r", libraryID: "lib", author: author, bookCount: books))
    }
    #expect(label(.book, author: "Larry Niven") == "Audiobook · Larry Niven")
    #expect(label(.series, books: 5) == "Series · 5 books")
    #expect(label(.author, books: 1) == "Author · 1 book")
    #expect(label(.series) == "Series")
    #expect(label(.show) == "Podcast")
  }

  private struct CachedCovers: ArtworkServing {
    let bytes: Data
    let items: Set<String>
    var defaultSource: ArtworkSource? { .audiobookshelf(ArtworkAccountScope("server")) }
    func data(for key: ArtworkKey) async -> Data? { items.contains(key.itemID) ? bytes : nil }
    func needsRefresh(_ key: ArtworkKey) async -> Bool { false }
    func fetch(_ key: ArtworkKey) async throws -> CoverImageResult {
      Issue.record("indexing must never fetch")
      throw APIError.notFound
    }
  }

  /// Every kind with a cover gets one, a series through the book it borrows from, and rows whose
  /// cover is not cached yet are counted so a later pass can repair them.
  @Test func everyKindWithACoverIsIndexedWithIt() async throws {
    guard #available(iOS 27.0, *) else { return }
    let bytes = try #require(
      UIGraphicsImageRenderer(size: CGSize(width: 50, height: 50)).image { _ in }.jpegData(compressionQuality: 1))
    let writer = LibraryIndexWriter(indexName: "whirr-test-\(UUID().uuidString)")
    writer.artwork = CachedCovers(bytes: bytes, items: ["b", "e", "s"])
    let book = SpotlightLibraryEntry(kind: .book, title: "Book", itemID: "b", libraryID: "lib")
    let show = SpotlightLibraryEntry(kind: .show, title: "Show", itemID: "s", libraryID: "lib")
    let series = SpotlightLibraryEntry(kind: .series, title: "Series", itemID: "x", libraryID: "lib")
    let author = SpotlightLibraryEntry(kind: .author, title: "Author", itemID: "b", libraryID: "lib")
    let uncached = SpotlightLibraryEntry(kind: .book, title: "New", itemID: "n", libraryID: "lib")
    #expect(await writer.thumbnail(book) != nil)
    let ebook = SpotlightLibraryEntry(kind: .ebook, title: "Ebook", itemID: "e", libraryID: "lib")
    #expect(await writer.thumbnail(ebook) != nil)
    #expect(await writer.thumbnail(show) != nil)
    #expect(await writer.thumbnail(series.borrowingCover(of: book)) != nil)
    #expect(await writer.thumbnail(series) == nil)
    #expect(await writer.thumbnail(author) == nil)
    #expect(try await writer.missingCovers([book, show, series, author, uncached]) == 1)
    let missing = try await writer.write(
      [book, author, uncached], domain: "domain", expected: writer.clientState(), state: Data("one".utf8))
    #expect(missing == 1)
    try await writer.clear()
  }

  /// The write and the later check must agree, or its domain is rewritten on every full pass.
  @Test func anUndecodableCoverIsNotCountedAsMissing() async throws {
    guard #available(iOS 27.0, *) else { return }
    let writer = LibraryIndexWriter(indexName: "whirr-test-\(UUID().uuidString)")
    writer.artwork = CachedCovers(bytes: Data("not an image".utf8), items: ["b"])
    let book = SpotlightLibraryEntry(kind: .book, title: "Book", itemID: "b", libraryID: "lib")
    #expect(await writer.thumbnail(book) == nil)
    let missing = try await writer.write(
      [book], domain: "domain", expected: writer.clientState(), state: Data("one".utf8))
    #expect(missing == 0)
    #expect(try await writer.missingCovers([book]) == 0)
    try await writer.clear()
  }

  /// A podcast's cached cover can be megabytes; the index keeps only a 168 px copy.
  @Test func thumbnailsAreDownscaledBeforeIndexing() async throws {
    guard #available(iOS 27.0, *) else { return }
    let cover = UIGraphicsImageRenderer(
      size: CGSize(width: 1400, height: 900),
      format: {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return format
      }()
    ).jpegData(withCompressionQuality: 1) { context in
      UIColor.systemTeal.setFill()
      context.fill(CGRect(x: 0, y: 0, width: 1400, height: 900))
    }
    let thumbnail = try #require(await LibraryIndexWriter.downscaled(cover))
    let image = try #require(UIImage(data: thumbnail))
    #expect(max(image.size.width * image.scale, image.size.height * image.scale) == 168)
    #expect(thumbnail.count < cover.count)
    #expect(await LibraryIndexWriter.downscaled(Data("not an image".utf8)) == nil)
  }
}

extension LibraryDiscoveryIntentTests {
  /// A wipe deletes every item and, with them, the last generation. `LibraryIndexCoordinator`
  /// relies on that to treat the index as lost: were the generation to survive, the next bind
  /// would find every recorded digest still current and rewrite nothing.
  @Test func clearingTheIndexInvalidatesItsLastGeneration() async throws {
    guard #available(iOS 27.0, *) else { return }
    let writer = LibraryIndexWriter(indexName: "whirr-test-\(UUID().uuidString)")
    let generation = Data("generation".utf8)
    _ = try await writer.write([], domain: "domain", expected: writer.clientState(), state: generation)
    #expect(try await writer.clientState() == generation)
    try await writer.clear()
    #expect(try await writer.clientState() != generation)
  }

  @Test func donationFailureSurvivesLaunchAndPreventsReuse() async throws {
    guard #available(iOS 27.0, *) else { return }
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let state = LibraryCleanup(directory: directory)
    try await state.wipe(for: "before", index: {}, donations: {}, suggestions: {})
    var steps: [Int] = []
    do {
      try await state.wipe(
        for: nil, index: { steps.append(1) },
        donations: {
          steps.append(2)
          throw LibraryFailure.unavailable
        }, suggestions: { steps.append(3) })
      Issue.record("The wipe should remain pending")
    } catch LibraryFailure.unavailable {}
    #expect(steps == [1, 2, 3])
    let restored = LibraryCleanup(directory: directory)
    #expect(restored.requiresWipe(for: "before"))
    #expect(restored.requiresWipe(for: nil))
    try await restored.wipe(for: nil, index: {}, donations: {}, suggestions: {})
    #expect(!LibraryCleanup(directory: directory).requiresWipe(for: nil))
  }
}

extension LibraryDiscoveryIntentTests {
  @Test func backgroundExpirationLeavesSharedBaselineAlive() async throws {
    guard #available(iOS 27.0, *) else { return }
    let discovery = LibraryDiscovery()
    let (events, signal) = AsyncStream<Set<LibraryIndexChange>>.makeStream()
    var passes = 0
    discovery.startBaseline(events) { passes += 1 }
    let wake = discovery.backgroundWork()
    wake.expire()
    signal.yield([.full])
    signal.finish()
    try await wake.task.value
    #expect(passes == 1)
    let owned = discovery.backgroundWork()
    owned.expire()
    #expect(owned.task.isCancelled)
  }

  @Test func routineUpdatesDoNotRevalidateDonations() {
    guard #available(iOS 27.0, *) else { return }
    let rss = LibraryEntityID.rssEpisode(String(repeating: "a", count: 64), String(repeating: "b", count: 64)).rawValue
    let history: Set<String> = ["book:a", "book:b", "episode:abs:s/e", rss]
    let libraries = ["book:a": "A", "book:b": "B"]
    func checked(_ changes: Set<LibraryIndexChange>) -> Set<String> {
      LibraryDiscovery.donationsToCheck(history, libraries: libraries, changes: changes)
    }
    #expect(checked([.personal, .suggestions]).isEmpty)
    #expect(checked([.catalogue("A")]) == ["book:a"])
    #expect(checked([.nativeEpisodes]) == [rss])
    #expect(checked([.serverEpisodes]) == ["episode:abs:s/e"])
    #expect(checked([.full]) == history)
  }
}
