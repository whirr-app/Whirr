import AppIntents
import AppModel
import Foundation
import Observation
import Persistence

@available(iOS 27.0, *)
extension LibraryDiscovery {
  func observePlayback(_ token: UUID) {
    guard epoch == token, let playback = graph?.playback else { return }
    let current: CompanionSelection? = withObservationTracking {
      guard playback.phase == .playing, let item = playback.loadedItemID,
        let source = PodcastSourceIdentity(itemId: item)
      else { return nil }
      return CompanionSelection(source: source, episodeID: playback.loadedEpisodeID)
    } onChange: { [weak self] in
      guard let self else { return }
      Task { @MainActor in self.observePlayback(token) }
    }
    guard let current, lastDonation != current else { return }
    lastDonation = current
    enqueue { [self] in
      guard admitted, let resolver = graph?.resolver else { return }
      let row = try await resolver.reader.playable(
        accountID: resolver.accountID, itemID: current.itemID, episodeID: current.episodeID)
      guard token == epoch, admitted, let row, let id = LibraryEntityID(row) else { return }
      let intent = PlayAudioIntent()
      if let book = BookEntity(row) {
        intent.audioEntity = .audiobook(book)
      } else if let episode = PodcastEpisodeEntity(row) {
        intent.audioEntity = .podcastEpisode(episode)
      } else {
        return
      }
      intent.playbackAttributes = []
      if row.kind == .book { donatedLibraries[id.rawValue] = row.libraryID }
      if !cleanup.donated.contains(id.rawValue) { try cleanup.record(cleanup.donated.union([id.rawValue])) }
      _ = try await IntentDonationManager.shared.donate(intent: intent)
    }
  }

  static func donationsToCheck(_ history: Set<String>, libraries: [String: String], changes: Set<LibraryIndexChange>)
    -> Set<String>
  {
    if changes.contains(.full) { return history }
    guard !changes.subtracting([.personal, .suggestions]).isEmpty else { return [] }
    return history.filter { id in
      switch LibraryEntityID(rawValue: id) {
      case .book: return libraries[id].map { changes.contains(.catalogue($0)) } ?? true
      case .episode: return changes.contains(.serverEpisodes)
      case .rssEpisode: return changes.contains(.nativeEpisodes)
      default: return false
      }
    }
  }

  /// The full baseline restores the library of donated books in memory. Saved ids
  /// deliberately omit the library, so re-resolve a missing book in case it moved.
  func pruneDonations(
    rows: [SpotlightLibraryEntry], indexed: Set<String>, resolver: LibraryEntityResolver,
    changes: Set<LibraryIndexChange>
  ) async throws {
    let history = Self.donationsToCheck(cleanup.donated, libraries: donatedLibraries, changes: changes)
    guard !history.isEmpty else { return }
    func remember(_ entries: [SpotlightLibraryEntry]) {
      for row in entries where row.kind == .book {
        let id = LibraryEntityID.book(row.itemID).rawValue
        if history.contains(id) { donatedLibraries[id] = row.libraryID }
      }
    }
    remember(rows)
    if !history.isSubset(of: indexed) {
      let missing = history.subtracting(indexed)
      // Falling out of the newest twenty need not mean deletion.
      let existing = try await resolver.resolve(Array(missing))
      remember(existing)
      let removed = missing.subtracting(existing.compactMap { LibraryEntityID($0)?.rawValue })
      for id in removed {
        try Task.checkCancellation()
        donatedLibraries[id] = nil
        let identifier: EntityIdentifier
        switch LibraryEntityID(rawValue: id) {
        case .book: identifier = EntityIdentifier(for: BookEntity.self, identifier: id)
        default: identifier = EntityIdentifier(for: PodcastEpisodeEntity.self, identifier: id)
        }
        _ = try await IntentDonationManager.shared.deleteDonations(matching: .entityIdentifier(identifier))
      }
      if !removed.isEmpty { try cleanup.record(cleanup.donated.subtracting(removed)) }
    }
  }

  func updateSuggestions(rows: [SpotlightLibraryEntry], resolver: LibraryEntityResolver) async throws {
    try Task.checkCancellation()
    var candidates = rows.filter { $0.inProgress && $0.isListenable }.sorted {
      ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast)
    }
    if let head = await graph?.queue.peekNextLive()?.identity {
      let next: SpotlightLibraryEntry?
      if let row = rows.first(where: { $0.isPlayable(itemID: head.itemID, episodeID: head.episodeID) }) {
        next = row
      } else {
        next = try await resolver.reader.playable(
          accountID: resolver.accountID, itemID: head.itemID, episodeID: head.episodeID)
      }
      if let next {
        candidates.removeAll { $0 == next }
        candidates.insert(next, at: 0)
      }
    }
    try Task.checkCancellation()
    let entities: [any AppEntity] = candidates.prefix(5).compactMap { row in
      if let book = BookEntity(row) { return book }
      return PodcastEpisodeEntity(row)
    }
    let key = candidates.prefix(5).map(\.suggestionKey)
    guard key != lastSuggestions else { return }
    if entities.isEmpty {
      try await RelevantEntities.shared.removeAllEntities(for: .audio(.nowPlaying))
    } else {
      try await RelevantEntities.shared.updateEntities(entities, for: .audio(.nowPlaying))
    }
    lastSuggestions = key
  }
}

extension SpotlightLibraryEntry {
  /// Identity, order and every field a suggested entity displays; never progress or activity times.
  fileprivate var suggestionKey: String {
    [
      LibraryEntityID(self)?.rawValue, title, author, narrator, series, showTitle,
      publishedAt.map { "\($0.timeIntervalSince1970)" }, duration.map { "\($0)" },
    ].map { $0 ?? "" }.joined(separator: "\u{1F}")
  }

  /// The book or episode row for a playable identity, never its show, author or series.
  fileprivate func isPlayable(itemID: String, episodeID: String?) -> Bool {
    self.itemID == itemID && self.episodeID == episodeID && isListenable
  }

  fileprivate var isListenable: Bool { kind == .book || kind == .episode }
}
