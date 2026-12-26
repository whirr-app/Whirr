import ABSApi
import AppIntents
import AppModel
import CoreSpotlight
import Foundation
import ImageIO
import Persistence
import UniformTypeIdentifiers

@available(iOS 27.0, *)
@MainActor
final class LibraryIndexWriter: SearchIndexWriting {
  private let index: CSSearchableIndex
  var artwork: (any ArtworkServing)?
  /// Set by the first index change of a pass: only then is the background retry worth booking.
  var changed = false {
    didSet { if changed, !oldValue { LibraryRefill.schedule() } }
  }
  init(indexName: String = "whirr-library") {
    index = CSSearchableIndex(name: indexName, protectionClass: .completeUntilFirstUserAuthentication)
  }

  func clientState() async throws -> Data? { try await index.fetchLastClientState() }
  func delete(domain: String) async throws {
    changed = true
    try await index.deleteSearchableItems(withDomainIdentifiers: [domain])
  }
  func clear() async throws { try await index.deleteAllSearchableItems() }

  static func item(_ row: SpotlightLibraryEntry, domain: String) async -> CSSearchableItem? {
    guard let id = LibraryEntityID(row)?.rawValue else { return nil }
    let item: CSSearchableItem
    switch row.kind {
    case .book:
      guard let entity = BookEntity(row) else { return nil }
      item = await CSSearchableItem(appEntity: entity)
    case .ebook:
      guard let entity = EbookEntity(row) else { return nil }
      item = await CSSearchableItem(appEntity: entity)
    case .show:
      guard let entity = PodcastShowEntity(row) else { return nil }
      item = await CSSearchableItem(appEntity: entity)
    case .episode:
      guard let entity = PodcastEpisodeEntity(row) else { return nil }
      item = await CSSearchableItem(appEntity: entity)
    case .author:
      guard let entity = AuthorEntity(row) else { return nil }
      item = await CSSearchableItem(appEntity: entity)
    case .series:
      guard let entity = SeriesEntity(row) else { return nil }
      item = await CSSearchableItem(appEntity: entity)
    }
    item.uniqueIdentifier = id
    item.domainIdentifier = domain
    item.expirationDate = .distantFuture
    let fields = item.attributeSet
    fields.title = row.title
    fields.displayName = row.title
    fields.keywords = [row.author, row.narrator, row.series, row.showTitle].compactMap { $0 }
    fields.contentDescription = LibraryResultLabel.text(for: row)
    fields.contentURL = nil
    fields.thumbnailURL = nil
    return item
  }

  /// The cached widths to try, widest first. Nil for a row with no cover to draw: an author, or a
  /// series with no local book to borrow from.
  private func coverKeys(_ row: SpotlightLibraryEntry) -> [ArtworkKey]? {
    guard let artwork, row.kind != .author, row.kind != .series || row.artworkItemID != nil else { return nil }
    let source: ArtworkSource
    if let feedID = PodcastSourceIdentity(itemId: row.itemID)?.rssFeedId {
      guard let url = row.artworkURL, let feed = RSSArtworkSource(feedID: feedID, artworkURL: url, feedURL: row.feedURL)
      else { return nil }
      source = .rss(feed)
    } else {
      guard let abs = artwork.defaultSource else { return nil }
      source = abs
    }
    return [168, 112, 56].map { width in
      ArtworkKey(
        source: source, itemID: row.artworkItemID ?? row.itemID, variant: .libraryThumbnail(pixelWidth: width),
        revision: ArtworkRevision(serverUpdatedAt: row.serverUpdatedAt))
    }
  }

  private func cachedCover(_ keys: [ArtworkKey]) async -> Data? {
    for key in keys {
      if let bytes = await artwork?.data(for: key) { return bytes }
    }
    return nil
  }

  /// One row's cover for a Siri or Shortcuts list, from the local cache only.
  func thumbnail(_ row: SpotlightLibraryEntry) async -> Data? {
    guard let keys = coverKeys(row), let bytes = await cachedCover(keys) else { return nil }
    // RSS returns its full cached cover for every variant: always resize before it leaves the app.
    return await Self.downscaled(bytes)
  }

  func missingCovers(_ entries: [SpotlightLibraryEntry]) async throws -> Int {
    var held = [ArtworkKey: Bool]()
    var missing = 0
    for row in entries {
      try Task.checkCancellation()
      guard let keys = coverKeys(row) else { continue }
      let present: Bool
      if let known = held[keys[0]] { present = known } else { present = await cachedCover(keys) != nil }
      held[keys[0]] = present
      if !present { missing += 1 }
    }
    return missing
  }

  /// Every index copy is at most 168 px on its long side, off the main actor.
  @concurrent nonisolated static func downscaled(_ data: Data, maxPixelSize: Int = 168) async -> Data? {
    let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
    let options =
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
      ] as CFDictionary
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
    let output = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return output as Data
  }

  func write(_ entries: [SpotlightLibraryEntry], domain: String, expected: Data?, state: Data) async throws -> Int {
    changed = true
    var items = [CSSearchableItem]()
    // Keyed by the widest variant: episodes of one show share their artwork.
    var thumbnails = [ArtworkKey: Data?]()
    var missing = 0
    for row in entries {
      try Task.checkCancellation()
      guard let item = await Self.item(row, domain: domain) else { throw LibraryFailure.unavailable }
      if let keys = coverKeys(row) {
        let cover: Data?
        if let known = thumbnails[keys[0]] { cover = known } else { cover = await thumbnail(row) }
        thumbnails.updateValue(cover, forKey: keys[0])
        item.attributeSet.thumbnailData = cover
        // Counted by cache presence, as `missingCovers` does: an undecodable cover counted here
        // would look like a gain on every full pass.
        if cover == nil, await cachedCover(keys) == nil { missing += 1 }
      }
      items.append(item)
    }
    try Task.checkCancellation()
    // The first batch has no previous generation to compare against. A fresh named index
    // can reject the conditional form with mismatchedClientState even after returning empty data.
    let current = try await clientState()
    guard current == expected else { throw LibraryFailure.unavailable }
    index.beginBatch()
    do { try await index.indexSearchableItems(items) } catch {
      try? await index.endBatch(withClientState: expected ?? Data())
      throw error
    }
    if let expected, !expected.isEmpty {
      try await index.endIndexBatch(expectedClientState: expected, newClientState: state)
    } else {
      try await index.endBatch(withClientState: state)
    }
    return missing
  }
}
