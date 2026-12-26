import AppIntents
import AppModel
import CoreSpotlight
import Foundation
import Persistence

@available(iOS 27.0, *)
nonisolated protocol LibraryMediaEntity: IndexedEntity where ID == String {
  static var kind: SpotlightLibraryEntry.Kind { get }
  init?(_ row: SpotlightLibraryEntry)
}

/// An entity whose cover the system may ask for while it draws a list of results.
@available(iOS 27.0, *)
nonisolated protocol LibraryCoverEntity: LibraryMediaEntity {
  /// Set only by queries. An indexed or suggested entity must not load its cover here: the index
  /// writer copies its own.
  var offersCover: Bool { get set }
}

@available(iOS 27.0, *)
nonisolated extension LibraryCoverEntity {
  func representation(title: String, label: String) -> DisplayRepresentation {
    guard offersCover else { return DisplayRepresentation(title: "\(title)", subtitle: "\(label)") }
    let id = id
    return DisplayRepresentation(title: "\(title)", subtitle: "\(label)") {
      try await LibraryDiscovery.shared.cover(id: id).map { DisplayRepresentation.Image(data: $0) }
    }
  }
}

@available(iOS 27.0, *)
nonisolated protocol LibraryQuery: IndexedEntityQuery where Entity: LibraryMediaEntity {}

@available(iOS 27.0, *)
nonisolated extension LibraryQuery {
  private func entity(_ row: SpotlightLibraryEntry) -> Entity? {
    guard let entity = Entity(row) else { return nil }
    guard var covered = entity as? any LibraryCoverEntity else { return entity }
    covered.offersCover = true
    return covered as? Entity
  }
  func entities(for identifiers: [String]) async throws -> [Entity] {
    try await LibraryDiscovery.shared.rows(ids: identifiers).compactMap(entity)
  }
  func suggestedEntities() async throws -> [Entity] {
    try await LibraryDiscovery.shared.suggestions(Entity.kind).compactMap(entity)
  }
  func entities(matching string: String) async throws -> [Entity] {
    try await LibraryDiscovery.shared.matches(Entity.kind, string).compactMap(entity)
  }
  func reindexAllEntities(indexDescription: CSSearchableIndexDescription) async throws {
    try await LibraryDiscovery.shared.reindex(rebuild: Entity.kind)
  }
  func reindexEntities(for identifiers: [String], indexDescription: CSSearchableIndexDescription) async throws {
    try await LibraryDiscovery.shared.reindex(ids: identifiers)
  }
}

@available(iOS 27.0, *)
@AppEntity(schema: .audio.audiobook)
struct BookEntity: IndexedEntity, LibraryCoverEntity {
  static let kind = SpotlightLibraryEntry.Kind.book
  static let defaultQuery = BookQuery()
  let id: String
  var title: String?
  var author: String?
  var narrator: String?
  var genre: String?
  var publisher: String?
  var seriesTitle: String?
  var releaseDate: Date?
  var purchaseDate: Date?
  var offersCover = false

  init?(_ row: SpotlightLibraryEntry) {
    guard row.kind == Self.kind, let key = LibraryEntityID(row) else { return nil }
    id = key.rawValue
    title = row.title
    author = row.author
    narrator = row.narrator
    seriesTitle = row.series
  }

  var displayRepresentation: DisplayRepresentation {
    representation(title: title ?? "", label: LibraryResultLabel.text(Self.kind, detail: author))
  }
  struct BookQuery: LibraryQuery, EntityStringQuery {
    typealias Entity = BookEntity
  }
}

/// A book with a document and no audio. It has no audio schema, so Siri is never offered it to play.
@available(iOS 27.0, *)
struct EbookEntity: IndexedEntity, LibraryCoverEntity {
  static let kind = SpotlightLibraryEntry.Kind.ebook
  static let defaultQuery = EbookQuery()
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "eBook"
  let id: String
  @Property(title: "Title") var title: String
  @Property(title: "Author") var author: String?
  @Property(title: "Series") var seriesTitle: String?
  var offersCover = false

  init?(_ row: SpotlightLibraryEntry) {
    guard row.kind == Self.kind, let key = LibraryEntityID(row) else { return nil }
    id = key.rawValue
    title = row.title
    author = row.author
    seriesTitle = row.series
  }

  var displayRepresentation: DisplayRepresentation {
    representation(title: title, label: LibraryResultLabel.text(Self.kind, detail: author))
  }
  struct EbookQuery: LibraryQuery, EntityStringQuery {
    typealias Entity = EbookEntity
  }
}

@available(iOS 27.0, *)
@AppEntity(schema: .audio.podcastShow)
struct PodcastShowEntity: IndexedEntity, LibraryCoverEntity {
  static let kind = SpotlightLibraryEntry.Kind.show
  static let defaultQuery = PodcastShowQuery()
  let id: String
  var title: String
  var showDescription: String?
  var offersCover = false

  init?(_ row: SpotlightLibraryEntry) {
    guard row.kind == Self.kind, let key = LibraryEntityID(row) else { return nil }
    id = key.rawValue
    title = row.title
  }

  var displayRepresentation: DisplayRepresentation {
    representation(title: title, label: LibraryResultLabel.text(Self.kind))
  }
  struct PodcastShowQuery: LibraryQuery, EntityStringQuery {
    typealias Entity = PodcastShowEntity
  }
}

@available(iOS 27.0, *)
@AppEntity(schema: .audio.podcastEpisode)
struct PodcastEpisodeEntity: IndexedEntity, LibraryCoverEntity {
  static let kind = SpotlightLibraryEntry.Kind.episode
  static let defaultQuery = PodcastEpisodeQuery()
  let id: String
  var title: String
  var showName: String?
  var show: PodcastShowEntity?
  var releaseDate: Date?
  var duration: Double?
  var offersCover = false

  init?(_ row: SpotlightLibraryEntry) {
    guard row.kind == Self.kind, let key = LibraryEntityID(row) else { return nil }
    id = key.rawValue
    title = row.title
    showName = row.showTitle
    releaseDate = row.publishedAt
    duration = row.duration
    if let name = row.showTitle {
      show = PodcastShowEntity(
        SpotlightLibraryEntry(
          kind: .show, title: name, itemID: row.itemID, libraryID: row.libraryID, feedFingerprint: row.feedFingerprint))
    }
  }

  var displayRepresentation: DisplayRepresentation {
    representation(title: title, label: LibraryResultLabel.text(Self.kind, detail: showName))
  }
  struct PodcastEpisodeQuery: LibraryQuery, EntityStringQuery {
    typealias Entity = PodcastEpisodeEntity
  }
}

@available(iOS 27.0, *)
struct AuthorEntity: IndexedEntity, LibraryMediaEntity {
  static let kind = SpotlightLibraryEntry.Kind.author
  static let defaultQuery = AuthorQuery()
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Author"
  let id: String
  @Property(title: "Name") var name: String
  @Property(title: "Book Count") var bookCount: Int?

  init?(_ row: SpotlightLibraryEntry) {
    guard row.kind == Self.kind, let key = LibraryEntityID(row) else { return nil }
    id = key.rawValue
    name = row.title
    bookCount = row.bookCount
  }

  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(title: "\(name)", subtitle: "\(LibraryResultLabel.text(Self.kind, bookCount: bookCount))")
  }
  struct AuthorQuery: LibraryQuery {
    typealias Entity = AuthorEntity
  }
}

@available(iOS 27.0, *)
struct SeriesEntity: IndexedEntity, LibraryMediaEntity {
  static let kind = SpotlightLibraryEntry.Kind.series
  static let defaultQuery = SeriesQuery()
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Series"
  let id: String
  @Property(title: "Name") var name: String
  @Property(title: "Book Count") var bookCount: Int?

  init?(_ row: SpotlightLibraryEntry) {
    guard row.kind == Self.kind, let key = LibraryEntityID(row) else { return nil }
    id = key.rawValue
    name = row.title
    bookCount = row.bookCount
  }

  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(title: "\(name)", subtitle: "\(LibraryResultLabel.text(Self.kind, bookCount: bookCount))")
  }
  struct SeriesQuery: LibraryQuery {
    typealias Entity = SeriesEntity
  }
}
