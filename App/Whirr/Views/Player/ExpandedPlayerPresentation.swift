import AppModel
import DesignSystem
import Persistence

/// Pure presentation logic behind `ExpandedPlayerView`: what to render and whether a control acts,
/// depending on whether retained-projection or live-session data wins. Testable without a view.
///
/// The retained projection is `PlaybackModel.displayedItem`: the last-played item's title/author
/// from the account's bookmark row (saved position `displayedItemPositionSeconds`, printed
/// position `displayedPositionSeconds`), available before this device opens a live session or
/// after one stops. Live data comes from the item's own prepared session: the item-detail fetch,
/// `PlaybackModel.currentTime`/`activeItemID`, `PlayerState.item?.chapters`. A not-yet-active
/// retained item has the first kind only.
enum ExpandedPlayerPresentation {

  typealias MetadataProminence = WhirrMetadataProminence

  /// The dimmer credit rungs are too faint on the darkest extracted palettes, especially for the
  /// byline below a two-line title. The shared token, so the item-detail hero (same author) can't
  /// disagree about credit brightness.
  static let authorProminence: MetadataProminence = .playerByline

  /// An episode's number is kept apart from its title and show so each surface can place it. The
  /// page has no date line, so the number leads its show line. The mini player scrolls its title
  /// but truncates the line beneath, where a leading number would leave little of the show, so
  /// there it leads the title.
  nonisolated struct DisplayedMetadata: Equatable {
    let title: String
    /// The show or author, without the episode number.
    let byline: String?
    /// The number lifted out of an episode's title; nil for a book or an unnumbered episode.
    var episodeNumber: Int? = nil

    /// The page's byline: "Ep 247 · The Rest Is Politics: US".
    var author: String? {
      byline.map { PodcastCopy.numbered($0, episodeNumber: episodeNumber) }
    }

    /// The mini player's title: "Ep 247 · Why It Will Backfire".
    var barTitle: String {
      PodcastCopy.numbered(title, episodeNumber: episodeNumber)
    }
  }

  /// Title and author are one spoken element, identity before position. They are separate SwiftUI
  /// elements because the overflow control sits in the author's row (a combined accessibility
  /// element spanning both would swallow the control), so the label is composed here and the
  /// author's own `Text` is hidden.
  static func metadataAccessibilityLabel(title: String, author: String?) -> String {
    guard let author, author.isEmpty == false else { return title }
    return "\(title). \(author)"
  }

  /// Title/author to render. `liveTitle` (the item-detail fetch's result, once loaded) always
  /// wins, since it reflects the library's current data rather than a snapshot from whenever the
  /// bookmark was last written. Until then, the retained projection or an identity-matched queue
  /// seed renders instead of a placeholder. The seed is display-only: it cannot make a different
  /// identity look like this screen, and a live detail result supersedes it.
  static func metadata(
    itemID: String, episodeID: String? = nil, displayedItem: PlaybackBookmark?,
    liveTitle: String?, liveAuthor: String?, metadataSeed: PlayerMetadataSeed? = nil
  ) -> DisplayedMetadata {
    let matchingSeed = metadataSeed.flatMap { seed -> PlayerMetadataSeed? in
      guard seed.identity.itemID == itemID, seed.identity.episodeID == episodeID else { return nil }
      return seed
    }

    if let episodeID {
      if let displayedItem,
        displayedItem.serverItemId == itemID,
        displayedItem.episodeID == episodeID
      {
        return episodeMetadata(
          displayedItem, author: displayedItem.showTitle ?? liveTitle ?? displayedItem.author)
      }
      // A seed's title is already stripped (`episodeMetadata` or the queue row built it), so it is
      // not stripped again: its lines then match what the loaded path produces.
      if let matchingSeed {
        return seededMetadata(matchingSeed)
      }
      return DisplayedMetadata(title: "Loading…", byline: nil)
    }
    if let liveTitle {
      return DisplayedMetadata(title: liveTitle, byline: liveAuthor)
    }
    if let displayedItem, displayedItem.serverItemId == itemID, displayedItem.episodeID == nil {
      return DisplayedMetadata(title: displayedItem.title, byline: displayedItem.author)
    }
    if let matchingSeed {
      return seededMetadata(matchingSeed)
    }
    return DisplayedMetadata(title: "Loading…", byline: nil)
  }

  private static func seededMetadata(_ seed: PlayerMetadataSeed) -> DisplayedMetadata {
    DisplayedMetadata(title: seed.title, byline: seed.author, episodeNumber: seed.episodeNumber)
  }

  /// An episode's title without its leading number, which `DisplayedMetadata` places per surface.
  /// A bookmark without its own episode title shows the show's, which is not an episode title to
  /// strip.
  private static func episodeMetadata(_ bookmark: PlaybackBookmark, author: String?)
    -> DisplayedMetadata
  {
    guard let episodeTitle = bookmark.episodeTitle, episodeTitle.isEmpty == false else {
      return DisplayedMetadata(title: bookmark.title, byline: author)
    }
    let numbered = NumberedEpisodeTitle(episodeTitle)
    return DisplayedMetadata(title: numbered.title, byline: author, episodeNumber: numbered.number)
  }
}
