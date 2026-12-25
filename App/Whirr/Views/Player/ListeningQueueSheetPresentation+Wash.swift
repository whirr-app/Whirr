import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI

/// The queue's own colour. It is taken from one anchor cover, never inherited from whoever
/// presents the queue: an inherited tint is how a Home-raised queue painted the app accent and a
/// player-raised one painted `Color.primary`. Pure: no view, no environment.
nonisolated extension ListeningQueueSheetPresentation {
  /// The cover the queue's colour comes from.
  struct WashAnchor: Sendable, Equatable {
    let itemID: String
    let revision: ArtworkRevision
    let source: ArtworkSource?
  }

  /// The playing item's cover; with nothing loaded, the Next row's; with an empty queue, none.
  static func washAnchor(
    nowPlayingItemID: String?, nowPlayingSource: ArtworkSource?,
    rows: [ListeningQueueViewPresentation.Row]
  ) -> WashAnchor? {
    if let nowPlayingItemID {
      return WashAnchor(itemID: nowPlayingItemID, revision: .unversioned, source: nowPlayingSource)
    }
    guard let next = rows.first(where: \.isSelectable) else { return nil }
    return WashAnchor(
      itemID: next.identity.itemID, revision: next.artworkRevision,
      source: next.providerArtworkSource)
  }

  /// The contrast floor the accent keeps on the page wash: a mark and a progress bar's (SC 1.4.11).
  static let accentMinimumRatio = 3.0

  /// Which colour the queue tints with.
  enum AccentSource: Sendable, Equatable {
    case cover
    case neutralInk
  }

  /// The anchor's accent when its wash has one, otherwise neutral ink. Never the app accent.
  static func accentSource(for wash: CoverWash?) -> AccentSource {
    wash?.accentColor == nil ? .neutralInk : .cover
  }

  static func accent(for wash: CoverWash?) -> Color {
    switch accentSource(for: wash) {
    case .cover:
      wash?.accentColor(on: .page, minimumRatio: accentMinimumRatio) ?? neutralAccent
    case .neutralInk:
      neutralAccent
    }
  }

  static let neutralAccent = WhirrColorToken.textPrimary.color
}
