import AppModel
import Foundation
import Observation
import Persistence
import os

/// Only resolved local identifiers reach the scene, with what the first frame needs: an author or
/// series title from the same row, or a book's or show's stored summary (`LibraryOpenSeeds`).
/// Display data and spoken queries live in memory only.
enum LibraryOpenRequest: Equatable {
  case book(String, seed: ItemSummary? = nil)
  case show(String, seed: ItemSummary? = nil)
  case episode(String, String)
  case author(String, String, title: String)
  case series(String, String, title: String)
  case search(String)

  /// `nil` for a row that lacks an identifier its screen needs. The row must be one the current
  /// graph resolved: a title arriving with a system activity is never used.
  init?(_ row: SpotlightLibraryEntry) {
    switch row.kind {
    case .book, .ebook: self = .book(row.itemID)
    case .show: self = .show(row.itemID)
    case .episode:
      guard let episode = row.episodeID else { return nil }
      self = .episode(row.itemID, episode)
    case .author, .series:
      guard let library = row.libraryID else { return nil }
      self =
        row.kind == .author
        ? .author(row.itemID, library, title: row.title) : .series(row.itemID, library, title: row.title)
    }
  }

  var screen: LibraryOpenScreen? {
    switch self {
    case .book(let id, _): .book(id)
    case .show(let id, _): .show(id)
    case .episode(let itemID, let episodeID): .episode(itemID, episodeID)
    case .author(let id, let library, _): .creator(.author(id: id, libraryID: library))
    case .series(let id, let library, _): .creator(.series(id: id, libraryID: library))
    case .search: nil
    }
  }

  /// Whether the open lands on a pushed page, which then replaces the previous screen at once: a
  /// push, or a player or settings sheet leaving, would keep that screen in view on the way in from
  /// Spotlight. An episode, and a book on a wide window, is a card and keeps its presentation.
  @MainActor
  func skipsAnimation(in navigation: NavigationModel) -> Bool {
    switch self {
    case .book: navigation.itemDetailPresentation == .push
    case .show, .author, .series: true
    case .episode, .search: false
    }
  }

  @MainActor
  func apply(
    to navigation: NavigationModel, showsPodcastsTab: Bool, seed: (String) -> Void
  ) {
    navigation.collapsePlayer()
    switch self {
    case .book(let id, let summary):
      navigation.navigate(to: .init(section: .library, path: [.itemDetail(itemID: id, seed: summary)]))
    case .show(let id, let summary):
      navigation.navigate(
        to: .init(
          section: showsPodcastsTab ? .podcasts : .home, path: [.podcastShow(itemID: id, seed: summary)]))
    case .episode(let itemID, let episodeID):
      navigation.dismissSettings()
      navigation.presentEpisode(.init(itemID: itemID, episodeID: episodeID))
    case .author(let id, let library, let title):
      let entity = AuthorSeriesEntity(kind: .author, entityID: id, name: title, libraryID: library)
      navigation.navigate(
        to: .init(section: .library, path: [.author(id: id, libraryID: library, seed: .init(entity: entity))]))
    case .series(let id, let library, let title):
      let entity = AuthorSeriesEntity(kind: .series, entityID: id, name: title, libraryID: library)
      navigation.navigate(
        to: .init(section: .library, path: [.series(id: id, libraryID: library, seed: .init(entity: entity))]))
    case .search(let query):
      seed(query)
      navigation.showSearchRoot()
    }
  }
}

/// An intent may finish before the active scene mounts. Consume the latest request once,
/// including when two scenes observe the same delivery. Graph changes clear the old request.
@MainActor @Observable
final class LibraryOpenMailbox {
  static let shared = LibraryOpenMailbox()

  /// An open's place in the order they were asked for.
  struct Ticket: Equatable {
    fileprivate let number: Int
  }

  @ObservationIgnored private var latestTicket = 0
  private(set) var generation = 0
  @ObservationIgnored private var pending: LibraryOpenRequest?
  /// How long the pending request has waited for a scene that can present it.
  @ObservationIgnored private var delivery: OSSignpostIntervalState?

  /// Only plain search terms reach the search screen: never a feed URL or link-shaped text.
  static func acceptsSearch(_ text: String) -> Bool {
    guard case .term = PodcastSearchInput(text) else { return false }
    return !SearchModel.isLinkShaped(text)
  }

  /// Take one before the first await. Nothing orders the reads that follow, so without it a slow
  /// first open would replace the second.
  func takeTicket() -> Ticket {
    latestTicket &+= 1
    return Ticket(number: latestTicket)
  }

  /// Does nothing if a later open has been asked for since `ticket` was taken.
  func post(_ request: LibraryOpenRequest, for ticket: Ticket) {
    guard ticket.number == latestTicket else { return }
    if case .search(let query) = request, !Self.acceptsSearch(query) { return }
    clear()
    pending = request
    delivery = CleanRoomPerformanceSignposts.beginInterval(
      "LibraryOpen.delivery", note: request.screen?.kind ?? "search")
    generation &+= 1
  }

  func take(mounted: Bool) -> LibraryOpenRequest? {
    guard mounted else { return nil }
    defer { clear() }
    if let pending { LibraryOpenSignposts.shared.consumed(pending.screen) }
    return pending
  }

  func clear() {
    pending = nil
    CleanRoomPerformanceSignposts.endInterval("LibraryOpen.delivery", state: delivery)
    delivery = nil
  }
}
