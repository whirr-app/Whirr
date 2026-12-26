import ABSApi
import Foundation
import Testing

@testable import Whirr

/// Pins that every palette surface extracts from one cover, so the colour a book saves does not
/// depend on which screen saw it first.
@MainActor
@Suite struct CoverPaletteSourceTests {
  private static let scope = ArtworkAccountScope("https://source.example.test#account=1")
  private static let revision = ArtworkRevision("rev-1")

  private static func key(_ variant: ArtworkVariant) -> ArtworkKey {
    ArtworkKey(accountScope: scope, itemID: "item", variant: variant, revision: revision)
  }

  private static let thumbnail = key(.libraryThumbnail(pixelWidth: 132))
  private static let hero = key(.highFidelity(pixelWidth: 4_096))
  private static var card: ArtworkKey { CoverPaletteSource.cardKey(for: thumbnail) }

  @Test("The palette source is the same artwork's home card")
  func cardKeyKeepsTheArtwork() {
    let card = CoverPaletteSource.cardKey(for: Self.hero)
    #expect(card.source == Self.hero.source)
    #expect(card.itemID == Self.hero.itemID)
    #expect(card.revision == Self.hero.revision)
    #expect(card.variant == .homeCard(pixelWidth: CoverPaletteSource.cardPixelWidth))
    #expect(CoverPaletteSource.cardKey(for: Self.thumbnail) == card)
  }

  /// A 2x device that drew, warmed or seeded a 280px card would extract from other pixels than an
  /// iPhone does, or never find the bytes it extracts from.
  @Test("2x and 3x devices draw the card the palette reads", arguments: [2.0, 3.0])
  func everyScaleDrawsThePaletteCard(scale: Double) {
    let drawn = ArtworkVariant.homeCard(
      displaySize: Double(HomeView.cardCoverSize), displayScale: scale)
    #expect(drawn == Self.card.variant)
    #expect(CoverImageView.seedVariants(displayScale: scale).contains(Self.card.variant))
  }

  @Test("Only the card fetch supplies canonical server bytes, while RSS shares one original")
  func canonicalDisplayFetch() throws {
    #expect(!CoverPaletteSource.suppliesCardBytes(Self.hero))
    #expect(CoverPaletteSource.suppliesCardBytes(Self.card))
    #expect(!CoverPaletteSource.suppliesCardBytes(Self.thumbnail))
    let rss = try #require(
      RSSArtworkSource(
        feedIdentity: "rss:42", artworkURL: URL(string: "https://img.test/show.jpg")!))
    for variant in [Self.thumbnail.variant, Self.hero.variant, Self.card.variant] {
      let key = ArtworkKey(source: .rss(rss), itemID: "rss:42", variant: variant, revision: Self.revision)
      #expect(CoverPaletteSource.suppliesCardBytes(key))
    }
  }

  @Test("A thumbnail surface reads the cached card, never its own thumbnail")
  func thumbnailSurfaceReadsTheCard() async {
    let thumbnailOnly = SourceArtworkProvider(cached: [Self.thumbnail: Data([1])])
    let missing = CoverPaletteService.CoverBytes.paletteSource(
      displayed: Self.thumbnail, coverClient: thumbnailOnly)
    #expect(await missing.cached() == nil)

    let both = SourceArtworkProvider(cached: [Self.thumbnail: Data([1]), Self.card: Data([2])])
    let present = CoverPaletteService.CoverBytes.paletteSource(
      displayed: Self.thumbnail, coverClient: both)
    #expect(await present.cached() == Data([2]))
  }

  @Test("A large surface waits for the card even when its own cover is cached")
  func largeSurfacePrefersTheCard() async {
    let both = SourceArtworkProvider(cached: [Self.hero: Data([3]), Self.card: Data([2])])
    let preferred = CoverPaletteService.CoverBytes.paletteSource(
      displayed: Self.hero, coverClient: both)
    #expect(await preferred.cached() == Data([2]))

    let heroOnly = SourceArtworkProvider(cached: [Self.hero: Data([3])])
    let fallback = CoverPaletteService.CoverBytes.paletteSource(
      displayed: Self.hero, coverClient: heroOnly)
    #expect(await fallback.cached() == nil)
  }

  @Test("The expanded player's palette key identifies the drawn cover without using its larger pixels")
  func expandedPlayerPaletteKeyIsItsDrawnCover() {
    let client = SourceArtworkProvider(cached: [:])
    let source = ArtworkSource.audiobookshelf(Self.scope)
    for scale: CGFloat in [2, 3] {
      let key = ExpandedPlayerView.paletteArtworkKey(
        itemID: "item", coverClient: client, source: source, displayScale: scale,
        revision: Self.revision)
      let drawn = CoverImageView.artworkKey(
        itemID: "item", client: client, source: source,
        displaySize: ExpandedPlayerView.artworkRequestSize, displayScale: scale,
        role: .highFidelity, revision: Self.revision)
      #expect(key == drawn)
      #expect(!CoverPaletteSource.suppliesCardBytes(key))
    }
  }
}

private actor SourceArtworkProvider: ArtworkServing {
  nonisolated let defaultSource: ArtworkSource? = nil
  let cached: [ArtworkKey: Data]

  init(cached: [ArtworkKey: Data]) {
    self.cached = cached
  }

  func fetch(_ key: ArtworkKey) async throws -> CoverImageResult {
    throw APIError.notFound
  }

  func data(for key: ArtworkKey) async -> Data? { cached[key] }

  func needsRefresh(_ key: ArtworkKey) async -> Bool { false }
}
