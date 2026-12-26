import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI

/// The queue's own colour (UN.2): the anchor cover's accent as the tint. The cards carry their own
/// covers' washes. Inline the player supplies both the canvas and the ink.
extension ListeningQueueSheet {
  /// The two covers the queue reads colour from, keyed so the task reruns only when either changes.
  struct WashRequest: Equatable {
    let anchor: ListeningQueueSheetPresentation.WashAnchor?
    let next: ListeningQueueSheetPresentation.WashAnchor?
  }

  var washRequest: WashRequest {
    guard style != .inline else { return WashRequest(anchor: nil, next: nil) }
    let rows = ListeningQueueViewPresentation.rows(model.items)
    let nowPlayingItemID = nowPlayingCard?.itemID
    let next = ListeningQueueSheetPresentation.washAnchor(
      nowPlayingItemID: nil, nowPlayingSource: nil, rows: rows.first.map { [$0] } ?? [])
    return WashRequest(
      anchor: ListeningQueueSheetPresentation.washAnchor(
        nowPlayingItemID: nowPlayingItemID,
        nowPlayingSource: nowPlayingItemID.flatMap { followedShowArtworkSources?.source(for: $0) },
        rows: rows),
      next: next)
  }

  var anchorWash: CoverWash? { washRequest.anchor.flatMap { washes[$0.itemID] } }

  var accent: Color { style == .inline ? .primary : ListeningQueueSheetPresentation.accent(for: anchorWash) }

  /// Palette resolution waits for the exact bytes requested by the visible cover.
  static func coverRequest(large: Bool) -> (size: CGFloat, role: CoverImageView.Role) {
    large
      ? (ExpandedPlayerView.artworkRequestSize, .highFidelity)
      : (ListeningQueueSheetPresentation.leadCoverSize, .libraryThumbnail)
  }

  /// Memory first, so a cover the shell already knows paints on the first frame, then the
  /// service's ordinary path. Each cover is resolved at the size it is drawn, so the request names
  /// bytes a visible `CoverImageView` is already fetching.
  func resolveWashes(_ request: WashRequest, largeAnchor: Bool = false) async {
    guard let paletteService else { return }
    let covers = [
      request.anchor.map { ($0, largeAnchor) },
      request.next.map { ($0, false) },
    ].compactMap { $0 }
    for (anchor, large) in covers {
      let revisions = [anchor.itemID: anchor.revision]
      let sources = anchor.source.map { [anchor.itemID: $0] } ?? [:]
      if let cached = paletteService.memoryCachedWashes(
        itemIDs: [anchor.itemID], revisionsByID: revisions, sourcesByID: sources)[anchor.itemID]
      {
        washes[anchor.itemID] = cached
        continue
      }
      let cover = Self.coverRequest(large: large)
      let resolved = await paletteService.resolveWashes(
        itemIDs: [anchor.itemID],
        displaySize: cover.size,
        displayScale: displayScale, artworkRole: cover.role, revisionsByID: revisions, sourcesByID: sources)
      guard Task.isCancelled == false else { return }
      if let wash = resolved[anchor.itemID] { washes[anchor.itemID] = wash }
    }
  }
}
