import ABSApi

/// The one cover every saved palette is extracted from, whichever surface asks.
///
/// ABS serves different files at different widths. Only the Home card can supply a saved
/// palette, even if a larger image arrives first. RSS keeps one original per artwork URL.
enum CoverPaletteSource {
  /// The home card's width, the same on every device so every device extracts the same colours.
  static let cardPixelWidth = ArtworkVariant.standardCardPixelWidth

  /// The home card key for the same artwork as `key`.
  static func cardKey(for key: ArtworkKey) -> ArtworkKey {
    cardKey(source: key.source, itemID: key.itemID, revision: key.revision)
  }

  /// The home card key for an artwork identity. The warm pass and every card surface build their
  /// key here, so the variant and width can never disagree.
  static func cardKey(
    source: ArtworkSource, itemID: String, revision: ArtworkRevision
  ) -> ArtworkKey {
    ArtworkKey(
      source: source, itemID: itemID, variant: .homeCard(pixelWidth: cardPixelWidth),
      revision: revision)
  }

  /// Only join a display operation that populates the canonical byte cache. RSS cache keys
  /// ignore the display variant, whereas a larger ABS rendition can pick a different hue.
  static func suppliesCardBytes(_ displayed: ArtworkKey) -> Bool {
    switch displayed.source {
    case .rss: true
    case .generated: false
    case .audiobookshelf: displayed.variant.pixelWidth == cardPixelWidth
    @unknown default: false
    }
  }
}
