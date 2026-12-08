import ABSApi
import Testing

@testable import Whirr

/// The one-thumbnail-size seeds: the card and the
/// 56-point thumbnail, and no other width.
@MainActor
struct ThumbnailCoverSeedTests {
  @Test("seeds are the card and the one thumbnail size, largest first")
  func seedsAreCardAndThumbnail() {
    #expect(
      CoverImageView.seedVariants(displayScale: 3) == [
        .homeCard(pixelWidth: 420),
        .libraryThumbnail(pixelWidth: 168),
      ])
  }

  @Test("no seed probes the dead 120-point show-header width")
  func noShowHeaderSeed() {
    let widths = CoverImageView.seedVariants(displayScale: 3).map(\.pixelWidth)
    #expect(widths.contains(360) == false)
  }
}
