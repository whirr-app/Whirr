import ABSApi
import CoreGraphics
import Persistence

extension ExpandedPlayerPresentation {

  /// The cover doubles as a quiet playback-state indicator: full-size and lifted while playback
  /// is intended, slightly recessed while paused. Scale and depth change together so they read as
  /// one transition.
  nonisolated struct ArtworkEmphasis: Equatable {
    let scale: CGFloat
    let shadowOpacity: Double
    let shadowRadius: CGFloat
    let shadowOffsetY: CGFloat
  }

  nonisolated static func artworkEmphasis(isPlaybackIntended: Bool) -> ArtworkEmphasis {
    if isPlaybackIntended {
      return ArtworkEmphasis(
        scale: 1, shadowOpacity: 0.24, shadowRadius: 28, shadowOffsetY: 18)
    }
    return ArtworkEmphasis(
      scale: 0.92, shadowOpacity: 0.12, shadowRadius: 12, shadowOffsetY: 7)
  }

  /// The provider source and revision the page's cover is keyed by.
  nonisolated struct ArtworkIdentity: Equatable {
    let source: ArtworkSource?
    let revision: ArtworkRevision
  }

  /// The loaded item's cover identity when it exists; until then an identity-matched seed's, so
  /// the page keys its cover as the mini player does from the first frame, not `unversioned`.
  nonisolated static func artworkIdentity(
    itemID: String, episodeID: String?, live: ArtworkIdentity?,
    metadataSeed: PlayerMetadataSeed?
  ) -> ArtworkIdentity {
    if let live { return live }
    guard let metadataSeed, metadataSeed.identity.itemID == itemID,
      metadataSeed.identity.episodeID == episodeID
    else { return ArtworkIdentity(source: nil, revision: .unversioned) }
    return ArtworkIdentity(
      source: metadataSeed.artworkSource, revision: metadataSeed.artworkRevision ?? .unversioned)
  }
}
