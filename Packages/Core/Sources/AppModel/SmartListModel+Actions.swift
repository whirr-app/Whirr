import Foundation
import Persistence

extension SmartListModel {
  /// Download All's most episodes at once, as Pocket Casts caps it.
  nonisolated public static let downloadAllCap = 100

  /// The episodes Download All would request, in list order, and whether more were eligible
  /// than the cap allows.
  public struct DownloadAllCandidates: Sendable, Equatable {
    public let episodes: [SmartListEpisode]
    public let exceedsCap: Bool

    public static let none = DownloadAllCandidates(episodes: [], exceedsCap: false)
  }

  // MARK: - Hiding a batch

  /// Hides every episode in one write. The banner's undo then shows them all again.
  public func hide(_ episodes: [SmartListEpisode]) async {
    guard episodes.isEmpty == false else { return }
    do {
      try await services.hiddenEpisodes.hide(
        listID: listID, episodes: episodes.map { ($0.itemID, $0.episodeID) })
      lastHidden = episodes.map {
        SmartListHiddenEpisodeRecord(listId: listID, itemID: $0.itemID, episodeID: $0.episodeID)
      }
      error = nil
    } catch {
      self.error = .hideFailed
    }
  }

  /// Shows again exactly the episodes the last hide hid, one or a batch.
  public func undoHide() async {
    let hidden = lastHidden
    guard hidden.isEmpty == false else { return }
    do {
      try await services.hiddenEpisodes.unhide(
        listID: listID, episodes: hidden.map { ($0.itemID, $0.episodeID) })
      if lastHidden == hidden { lastHidden = [] }
      error = nil
    } catch {
      self.error = .unhideFailed
    }
  }

  // MARK: - Download All

  /// The shown episodes with no download row of any state, in list order, across every match
  /// (not only the loaded page) and within the current search, capped at `downloadAllCap`.
  /// Nothing until `isPresenceResolved`: before it, a queued automatic download reads as absent,
  /// and a hand request would promote it. No availability filter: the reading already drops
  /// soft-deleted server episodes.
  public func downloadAllCandidates(
    isPresenceResolved: Bool, presence: (SmartListEpisode) -> ItemDownloadPresence
  ) async -> DownloadAllCandidates {
    guard isPresenceResolved, let reading else { return .none }
    guard
      let snapshot = try? await reading.fetchSnapshot(
        listID: listID, limit: Self.maximumRows, query: appliedQuery)
    else { return .none }
    let eligible = snapshot.episodes.filter { presence($0) == .none }
    return DownloadAllCandidates(
      episodes: Array(eligible.prefix(Self.downloadAllCap)),
      exceedsCap: eligible.count > Self.downloadAllCap)
  }
}
