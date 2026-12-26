import DesignSystem
import Foundation
import SwiftUI
import Testing

@testable import Whirr

/// The Listen and Read capsules' progress shade on a title with both formats: the capsule's ink
/// stays legible across the shade's edge on every canvas, and the shade is visibly a second tone.
@Suite struct ItemDetailPillProgressFillTests {
  /// Every page a cover can produce, at each pole and contrast setting, around the hue circle.
  private static var canvases: [(label: String, pair: WhirrAccentPair)] {
    var result: [(String, WhirrAccentPair)] = [
      ("black on gold", WhirrAccentPair(fill: WhirrRGBColor(0, 0, 0), ink: WhirrRGBColor(0.7, 0.53, 0.27))),
      ("neutral light", CoverAmbientPalette.fallbackCanvas(for: .light).primaryAction),
      ("neutral dark", CoverAmbientPalette.fallbackCanvas(for: .dark).primaryAction),
    ]
    for hue in stride(from: 0.0, to: 360.0, by: 6.0) {
      for lightness in [0.3, 0.5, 0.7, 0.72, 0.86, 0.95] {
        let chroma = OKLab.displayableChroma(
          lightness: lightness, hueRadians: hue * .pi / 180, upTo: 0.4)
        let cluster = CoverWashValue(
          oklabLightness: lightness, chroma: chroma, hueRadians: hue * .pi / 180
        ).rgbColor
        let evidence = CoverPageEvidence(average: cluster, cluster: cluster, clusterWeight: 0.5)
        let appearance = CoverAmbientPalette.palette(fromEvidence: evidence, accent: nil)
          .ambientAppearance
        let label = "hue \(hue), lightness \(lightness)"
        result.append(("dark \(label)", appearance.dark.primaryAction))
        result.append(("light \(label)", appearance.light.primaryAction))
        result.append(("dark+ \(label)", appearance.darkIncreasedContrast.primaryAction))
        result.append(("light+ \(label)", appearance.lightIncreasedContrast.primaryAction))
      }
    }
    return result
  }

  @Test("progress contrast is consistent and the label clears AA on both fills")
  func progressContrast() {
    for (label, pair) in Self.canvases {
      let (shade, ink) = ItemDetailPillProgressFill.colors(for: pair)
      #expect(abs(contrastRatio(shade, pair.fill) - 1.55) < 0.001, "\(label)")
      #expect(contrastRatio(shade, ink) >= 4.5, "\(label)")
      #expect(contrastRatio(pair.fill, ink) >= 4.5, "\(label)")
    }
  }

  @Test("the shade blends toward the ink")
  func shadeMovesTowardInk() {
    let pair = WhirrAccentPair(fill: WhirrRGBColor(0.8, 0.8, 1), ink: WhirrRGBColor(0, 0, 0))
    let (shade, ink) = ItemDetailPillProgressFill.colors(for: pair)
    #expect(shade.blue < pair.fill.blue)
    #expect(contrastRatio(shade, ink) >= ItemDetailPillProgressFill.minimumInkContrast)
  }

  @Test("the Listen capsule speaks whole percents and nothing below one")
  func listenedAccessibilityValue() {
    #expect(
      ItemDetailPlayButtonPresentation.listenedAccessibilityValue(fraction: 0.3)
        == "30 percent listened")
    #expect(ItemDetailPlayButtonPresentation.listenedAccessibilityValue(fraction: 0.004) == nil)
    #expect(ItemDetailPlayButtonPresentation.listenedAccessibilityValue(fraction: .nan) == nil)
  }
}
