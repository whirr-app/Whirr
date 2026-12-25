import AppModel
import DesignSystem
import Persistence
import SwiftUI

nonisolated extension PodcastShowViewPresentation {
  /// The label inside the Continue card, in sentence case like the Up Next card's "Next".
  static let continueEyebrow = "Continue"

  /// The Continue card's fill: the show's own wash, as Up Next's Next card takes its cover's, or
  /// the neutral card on a plain page, where the slot still needs a card to stand apart.
  static func continueCardFill(_ palette: ShowPalette) -> CoverWash {
    palette.headerWash ?? .neutral
  }

  /// The episode the show page's Continue slot holds, or nil for no slot.
  ///
  /// Suppress both candidates while this show starts or plays, even if the reader lags behind.
  /// The slot belongs to the plain list: it shows only under All, with no season, no search text
  /// and no selection in progress. The loaded episode wins when it is this show's and itself in
  /// progress; otherwise it is the reader's pick, Home's Continue Listening rule
  /// (`observedID`). Either must be in `episodes`, so the first frame's prefix, or an episode
  /// that has left the feed, shows no slot rather than a stale one.
  static func continueEpisode(
    observedID: String?,
    episodes: [PodcastEpisodeSummary],
    itemID: String,
    filter: PodcastEpisodeFilter,
    season: String?,
    query: String,
    isSelecting: Bool,
    loaded: ListeningIdentity?,
    isStartingOrPlaying: Bool
  ) -> PodcastEpisodeSummary? {
    guard
      filter == .all, season == nil, LibraryQuickFilter.fragments(query).isEmpty,
      isSelecting == false, isStartingOrPlaying == false
    else { return nil }
    if let loaded, loaded.itemID == itemID, let loadedID = loaded.episodeID,
      let episode = episodes.first(where: { $0.id == loadedID }),
      episode.progressSeconds > 0, episode.isFinished == false
    {
      return episode
    }
    guard let observedID else { return nil }
    return episodes.first { $0.id == observedID && $0.progressSeconds > 0 && !$0.isFinished }
  }

  /// What the list's insertion animation for the Continue card is keyed on: the episode playback
  /// would put in the slot on the plain list. It ignores the filter, season, search and selection
  /// gates, so a chip tap or a search swaps the list unanimated as before; only playback moving
  /// the card in or out slides the rows.
  static func continueSlotMotionKey(
    observedID: String?,
    episodes: [PodcastEpisodeSummary],
    itemID: String,
    loaded: ListeningIdentity?,
    isStartingOrPlaying: Bool
  ) -> String? {
    continueEpisode(
      observedID: observedID, episodes: episodes, itemID: itemID, filter: .all, season: nil,
      query: "", isSelecting: false, loaded: loaded, isStartingOrPlaying: isStartingOrPlaying)?.id
  }

  /// A `List` snaps a row inserted outside an animation, and the slot's inputs arrive from
  /// observation streams, so the list carries this as an implicit animation. Nil until the page has
  /// settled: the first load fills the slot a beat after the rows.
  static func continueSlotAnimation(isSettled: Bool, reduceMotion: Bool) -> Animation? {
    isSettled ? StateMotion.modeChange(reduceMotion: reduceMotion) : nil
  }

  /// How long after the page appears the Continue card starts to move.
  static let continueSlotSettleDelay: Duration = .milliseconds(600)
}
