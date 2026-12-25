import ABSApi
import AppModel
import DesignSystem
import Foundation
import Persistence

/// The Now Playing card above the queue (UN.3). Not a queue row: it cannot be dragged, swiped or
/// removed, and Clear never touches it. Pure: the playhead is read by the card's own leaf view.
nonisolated extension ListeningQueueSheetPresentation {
  struct NowPlayingCard: Sendable, Equatable {
    let itemID: String
    let episodeID: String?
    let title: String
    let subtitle: String
    let durationSeconds: Double?
  }

  /// Present only while something is playing (`nowPlayingIdentity` decides presence, as it does
  /// for the mini player), described by the retained bookmark.
  static func nowPlayingCard(
    nowPlaying: ListeningIdentity?, displayed: PlaybackBookmark?
  ) -> NowPlayingCard? {
    guard let nowPlaying, let displayed, displayed.serverItemId == nowPlaying.itemID else {
      return nil
    }
    if let episodeTitle = displayed.episodeTitle {
      return NowPlayingCard(
        itemID: displayed.serverItemId, episodeID: displayed.episodeID,
        title: NumberedEpisodeTitle(episodeTitle).title,
        subtitle: displayed.showTitle ?? displayed.title,
        durationSeconds: displayed.durationSeconds)
    }
    return NowPlayingCard(
      itemID: displayed.serverItemId, episodeID: nil, title: displayed.title,
      subtitle: displayed.author ?? "", durationSeconds: displayed.durationSeconds)
  }

  /// "6h 2m left", rounded as the player's own remainder is.
  static func nowPlayingTimeText(durationSeconds: Double?, positionSeconds: Double) -> String? {
    guard let durationSeconds, durationSeconds > 0 else { return nil }
    return DurationText.remaining(max(durationSeconds - max(positionSeconds, 0), 0))
  }

  static func nowPlayingAccessibilityLabel(_ card: NowPlayingCard, timeText: String?) -> String {
    [nowPlayingHeader, card.title, card.subtitle, timeText ?? ""]
      .filter { $0.isEmpty == false }.joined(separator: ", ")
  }

  /// The Now Playing and Next covers match the inline player's 64-point header thumbnail
  /// (`InlineUpNextPresentation.header`), so the sheet and the inline queue read as one design.
  static let leadCoverSize: CGFloat = 64

  static func coverSize(isNext: Bool) -> CGFloat {
    isNext ? leadCoverSize : PlayerMetric.queueRowCoverSize
  }

  static let nowPlayingHeader = "Now Playing"
  static let nowPlayingHint = "Opens the player."
  static let nextHeader = "Next"
}
