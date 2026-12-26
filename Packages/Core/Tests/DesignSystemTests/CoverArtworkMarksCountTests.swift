import SwiftUI
import Testing

@testable import DesignSystem

@Suite("Cover artwork count mark")
struct CoverArtworkMarksCountTests {
  @Test(
    "a count reads literally to 99, then 99+, and draws nothing at zero or below",
    arguments: [
      (nil, nil), (-1, nil), (0, nil), (1, "1"), (9, "9"), (10, "10"), (99, "99"), (100, "99+"),
      (843, "99+"),
    ] as [(Int?, String?)]
  )
  func countText(count: Int?, expected: String?) {
    #expect(CoverArtworkMarks.countText(count) == expected)
  }

  @Test("a count alone makes the marks non-empty; a zero count does not")
  func countCountsTowardsEmptiness() {
    #expect(CoverArtworkMarks(count: 2).isEmpty == false)
    #expect(CoverArtworkMarks(count: 0).isEmpty)
    #expect(CoverArtworkMarks.none.isEmpty)
  }

  @Test(
    "a cover's marks are capped by how many points it has",
    arguments: [
      (44, .xLarge), (63, .xLarge), (64, .xxxLarge), (99, .xxxLarge), (100, .accessibility2),
      (240, .accessibility2),
    ] as [(CGFloat, DynamicTypeSize)]
  )
  func typeSizeCap(side: CGFloat, expected: DynamicTypeSize) {
    #expect(CoverArtworkMarksOverlay.typeSizeCap(forCoverSide: side) == expected)
  }

  @Test("Count digits and ring contrast with both neutral badge fills")
  func neutralContrast() {
    for scheme in [ColorScheme.light, .dark] {
      for increased in [false, true] {
        let grey = BadgeFill.decide(
          colorScheme: scheme, reduceTransparency: true, increasedContrast: increased
        ).white
        let fill = WhirrRGBColor(grey, grey, grey)
        let ink = CoverCountMarkView.ink(on: fill)
        #expect(ink == (scheme == .dark ? WhirrRGBColor(1, 1, 1) : WhirrRGBColor(0, 0, 0)))
        #expect(contrastRatio(ink, fill) >= 7)
      }
    }
  }

  @Test("Count ink clears 4.5:1 across artwork hues and the black-to-white crossover")
  func artworkContrast() {
    for step in 0...255 {
      let value = Double(step) / 255
      let cover = CoverWashValue(hue: value, saturation: 1, brightness: 1).rgbColor
      for fill in [CoverWash.drainedMark(for: cover).rgbColor, WhirrRGBColor(value, value, value)] {
        #expect(contrastRatio(CoverCountMarkView.ink(on: fill), fill) >= 4.5)
      }
    }
  }
}
