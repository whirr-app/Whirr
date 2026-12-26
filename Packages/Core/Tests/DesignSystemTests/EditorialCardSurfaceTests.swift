import SwiftUI
import Testing

@testable import DesignSystem

@Suite("Editorial card surface")
@MainActor
struct EditorialCardSurfaceTests {
  @Test("light artwork fade blends the two tints over white", arguments: [0.03, 0.45, 0.71])
  func artworkFade(hue: Double) {
    let wash = CoverWash.from(hue: hue, saturation: 0.8, brightness: 0.7)
    let stop = LightArtworkFade.stop(wash, cardOpacity: 0.65, pageOpacity: 0.85)
    for channel in [\WhirrRGBColor.red, \WhirrRGBColor.green, \WhirrRGBColor.blue] {
      let subtle = 0.35 + 0.65 * wash.light.rgbColor[keyPath: channel]
      let strong = 0.15 + 0.85 * wash.lightPage.rgbColor[keyPath: channel]
      #expect(abs(stop[keyPath: channel] - (subtle + 0.8 * (strong - subtle))) < 1e-10)
    }
  }

  @Test("Home captions clear AA through the light artwork fade")
  func homeCaptions() {
    for step in 0..<72 {
      let wash = CoverWash.from(hue: Double(step) / 72, saturation: 0.8, brightness: 0.7)
      let ink = wash.lightSecondaryInk!.rgbColor
      for (card, page) in [(0.85, 1.0), (0.65, 0.85), (0.10, 0.22)] {
        let background = LightArtworkFade.stop(wash, cardOpacity: card, pageOpacity: page)
        #expect(contrastRatio(ink, background) >= 4.5)
      }
    }
  }

  @Test("nil wash leaves the surface unchanged")
  func nilWashDoesNotApplyChrome() {
    let modifier = EditorialCardSurfaceModifier(wash: nil)

    #expect(modifier.appliesChrome == false)
  }

  @Test("any wash applies editorial card chrome")
  func washAppliesChrome() {
    #expect(EditorialCardSurfaceModifier(wash: .neutral).appliesChrome)
    #expect(
      EditorialCardSurfaceModifier(
        wash: CoverWash.from(hue: 0.4, saturation: 0.8, brightness: 0.6)
      ).appliesChrome
    )
  }

  @Test("view extension installs the editorial card surface modifier")
  func viewExtensionInstallsModifier() {
    let identity = Color.clear.editorialCardSurface(nil)
    let chrome = Color.clear.editorialCardSurface(.neutral)

    #expect(String(reflecting: type(of: identity)).contains("EditorialCardSurfaceModifier"))
    #expect(String(reflecting: type(of: chrome)).contains("EditorialCardSurfaceModifier"))
  }
}
