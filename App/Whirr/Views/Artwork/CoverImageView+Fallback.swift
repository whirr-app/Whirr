import ABSApi
import SwiftUI
import UIKit

/// The show's cover drawn for an episode's own: as a stand-in while the episode's loads, and in
/// its place when it cannot be had.
extension CoverImageView {
  /// Only player covers publish this, and only while actually drawing the settled fallback.
  nonisolated struct FallbackPreference: PreferenceKey {
    static let defaultValue: DrawnArtwork.Fallback? = nil

    static func reduce(value: inout DrawnArtwork.Fallback?, nextValue: () -> DrawnArtwork.Fallback?) {
      value = value ?? nextValue()
    }
  }

  /// The fallback's cover while the primary loads: from the prepared cache on the first frame,
  /// else from what `loadStandInIfNeeded` fetched for this key.
  func standIn(for key: ArtworkKey) -> UIImage? {
    guard fallbackSource != nil else { return nil }
    if standInFor == key, let standInImage { return standInImage }
    return cache.firstImage(
      for: Self.standInKeys(for: key, fallbackSource: fallbackSource, seedVariants: seedVariants)
    )?.image
  }

  /// Fetches the fallback's cover to stand in for a primary that missed the prepared cache. The
  /// row that opened this view usually left it on disk, so this lands long before an episode's own
  /// first-time image does.
  func loadStandInIfNeeded(for key: ArtworkKey) async {
    let keys = Self.standInKeys(for: key, fallbackSource: fallbackSource, seedVariants: seedVariants)
    guard let fallbackKey = keys.first, cache.firstImage(for: keys) == nil else { return }
    let fetched = await pipeline.outcome(for: fallbackKey, priority: priority, client: client)
    guard Task.isCancelled == false, let image = fetched.image else { return }
    standInImage = image
    standInFor = key
  }

  /// Fetches the fallback's cover for a primary that ended without an image, once. A seed of the
  /// primary on screen outranks it (see `shouldDrawFallback`).
  func drawFallbackIfNeeded(for key: ArtworkKey, after outcome: ArtworkFetchOutcome) async {
    guard fallbackDrawnFor != key,
      Self.shouldDrawFallback(
        after: outcome, fallbackKey: Self.fallbackKey(for: key, fallbackSource: fallbackSource),
        seeded: validSeedImage(for: key) != nil),
      let fallbackKey = Self.fallbackKey(for: key, fallbackSource: fallbackSource)
    else { return }
    let fetched = await pipeline.outcome(for: fallbackKey, priority: priority, client: client)
    guard Task.isCancelled == false, let image = fetched.image else { return }
    fallbackImage = image
    fallbackDrawnFor = key
  }
}
