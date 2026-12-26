import SwiftUI
import Testing

@testable import DesignSystem

/// The near-white text set drawn on a dark wash. See `WashInk`.
@Suite("Wash ink")
struct WashInkTests {
  private static let hueCircle = (0..<72).map {
    CoverWash.from(hue: Double($0) / 72, saturation: 0.8, brightness: 0.7)
  }

  @Test("Pale show pages allow more artwork than the darkest blue wash")
  func lightShowArtwork() {
    let blue = CoverWash.from(hue: 2.0 / 3, saturation: 1, brightness: 0.5)
    let mint = CoverWash.from(hue: 0.43, saturation: 0.7, brightness: 0.56)
    let blueOpacity = PodcastHeaderInk.lightBackdropOpacity(on: blue)
    let mintOpacity = PodcastHeaderInk.lightBackdropOpacity(on: mint)
    #expect(blueOpacity > 0.24)
    #expect(mintOpacity > blueOpacity)
  }

  @Test("Light show metadata and title stay legible over even black artwork")
  func lightShowHeader() {
    for wash in Self.hueCircle + [.neutral] {
      let page = wash.lightPage.rgbColor
      let visible = 1 - PodcastHeaderInk.lightBackdropOpacity(on: wash)
      let ground = WhirrRGBColor(page.red * visible, page.green * visible, page.blue * visible)
      let ink = PodcastHeaderInk.lightColor(on: wash)
      #expect(contrastRatio(ink, ground) >= 4.5)
      #expect(contrastRatio(WhirrRGBColor(0, 0, 0), ground) >= 3)
    }
  }

  @Test("the dark ink clears AA on every dark card")
  func darkInkIsLegibleOnCards() {
    for wash in Self.hueCircle + [.neutral] {
      let card = wash.dark.rgbColor

      #expect(contrastRatio(WhirrRGBColor(1, 1, 1), card) >= 7)
      for increasedContrast in [false, true] {
        let secondary = WashInk.darkSecondary(on: card, increasedContrast: increasedContrast)
        #expect(contrastRatio(secondary, card) >= 4.5)
      }
      if let tint = wash.darkTint {
        #expect(contrastRatio(tint.rgbColor, card) >= 4.5)
      }
    }
  }

  /// The show page's header is drawn on the page wash.
  @Test("the dark secondary ink clears AA on every page wash")
  func darkSecondaryIsLegibleOnPageWashes() {
    for wash in Self.hueCircle {
      let page = wash.darkPage.rgbColor
      for increasedContrast in [false, true] {
        let secondary = WashInk.darkSecondary(on: page, increasedContrast: increasedContrast)
        #expect(contrastRatio(secondary, page) >= 4.5)
      }
    }
  }

  /// Destructive labels sit on the neutral cards of the storage controls and on a downloaded
  /// show's tinted card, where system red falls as low as 3.3:1.
  @Test("the dark destructive ink clears AA on every dark card")
  func darkDestructiveIsLegible() {
    for wash in Self.hueCircle + [.neutral] {
      #expect(contrastRatio(WashInk.darkDestructiveRGB, wash.dark.rgbColor) >= 4.5)
    }
  }

  @Test("the tint is a pale form of the cover's own hue")
  func tintIsAPaleFormOfTheCoverHue() {
    for (step, wash) in Self.hueCircle.enumerated() {
      guard let tint = wash.darkTint else {
        Issue.record("a hued wash carries a tint")
        continue
      }
      #expect(abs(tint.oklabLightness - 0.93) < 0.005)
      #expect(tint.oklabChroma <= 0.06 + 0.001)
      let hue = CoverWashValue(hue: Double(step) / 72, saturation: 1, brightness: 1)
      let drift = abs(tint.oklabHueDegrees - hue.oklabHueDegrees)
      #expect(min(drift, 360 - drift) < 1.5)
    }
    #expect(CoverWash.neutral.darkTint == nil)
  }

  // MARK: - The light appearance

  /// Secondary copy on a light wash takes a dark shade of the cover's hue: the neutral token is a
  /// cool slate, which reads dirty on a warm wash however well it measures. It clears AA on every
  /// ground it lands on: the card, the page, and a control fill on either.
  @Test("the light secondary ink clears AA on the card, the page and the control fill")
  func lightSecondaryIsLegibleOnEveryGround() throws {
    for wash in Self.hueCircle {
      let ink = try #require(wash.lightSecondaryInk).rgbColor
      let fill = try #require(wash.lightControlFill).rgbColor
      for ground in [wash.light.rgbColor, wash.lightPage.rgbColor, fill] {
        #expect(contrastRatio(ink, ground) >= 4.5)
      }
    }
  }

  @Test("Light show text clears AA after rounding the ink and background to 8-bit sRGB")
  func lightShowTextAfterRounding() throws {
    func rounded(_ color: WhirrRGBColor) -> WhirrRGBColor {
      func channel(_ value: Double) -> Double { (value * 255).rounded() / 255 }
      return WhirrRGBColor(channel(color.red), channel(color.green), channel(color.blue))
    }

    for wash in Self.hueCircle {
      let secondary = rounded(try #require(wash.lightSecondaryInk).rgbColor)
      let fill = rounded(try #require(wash.lightControlFill).rgbColor)
      let accent = try #require(wash.lightAccent).rgbColor
      #expect(contrastRatio(secondary, rounded(wash.lightPage.rgbColor)) >= 4.5)
      #expect(contrastRatio(secondary, fill) >= 4.5)
      #expect(contrastRatio(rounded(wash.lightControlMark(accent)), fill) >= 4.5)
    }
  }

  @Test("the light secondary ink is a shade of the cover's own hue")
  func lightSecondaryCarriesTheCoverHue() throws {
    for wash in Self.hueCircle {
      let ink = try #require(wash.lightSecondaryInk)
      #expect(ink.oklabChroma > 0.015)
      let drift = abs(ink.oklabHueDegrees - wash.light.oklabHueDegrees)
      #expect(min(drift, 360 - drift) < 3)
    }
  }

  /// The unselected chip and the play pill sit on a step-deeper shade of the wash, not a grey
  /// film. It must stay clearly apart from the selected chip, which the accent fills.
  @Test("the control fill is a step below both grounds and well above the accent")
  func controlFillSitsBetweenTheGroundAndTheAccent() throws {
    for wash in Self.hueCircle {
      let fill = try #require(wash.lightControlFill)
      let accent = try #require(wash.lightAccent)
      let ground = min(wash.light.oklabLightness, wash.lightPage.oklabLightness)
      #expect(fill.oklabLightness <= ground - CoverWash.lightControlFillStep + 0.005)
      #expect(fill.oklabLightness >= accent.oklabLightness + 0.15)
      let drift = abs(fill.oklabHueDegrees - wash.light.oklabHueDegrees)
      #expect(min(drift, 360 - drift) < 3)
    }
  }

  /// The play pill prints its label in the accent on the control fill: caption text, so 4.5:1.
  @Test("the accent mark on the control fill clears AA for text")
  func accentOnTheControlFillIsLegible() throws {
    for wash in Self.hueCircle {
      let fill = try #require(wash.lightControlFill).rgbColor
      let accent = try #require(wash.lightAccent).rgbColor
      #expect(contrastRatio(wash.lightControlMark(accent), fill) >= 4.5)
    }
  }

  /// A wash with no hue has nothing to tint with, so its controls keep the shared grey.
  @Test("a neutral wash keeps the shared ink and fill")
  func neutralWashKeepsTheSharedInk() {
    for wash in [CoverWash.neutral, .drainedNeutral] {
      #expect(wash.lightSecondaryInk == nil)
      #expect(wash.lightControlFill == nil)
    }
  }

  @Test("the light tint applies only on a hued wash in the light appearance")
  func lightTintScope() {
    let wash = Self.hueCircle[10]
    #expect(WashInk.lightWash(colorScheme: .light, wash: wash, increasedContrast: false) == wash)
    #expect(WashInk.lightWash(colorScheme: .dark, wash: wash, increasedContrast: false) == nil)
    #expect(WashInk.lightWash(colorScheme: .light, wash: nil, increasedContrast: false) == nil)
    // Increase Contrast paints the neutral card in the wash's place, so the ink follows it.
    #expect(WashInk.lightWash(colorScheme: .light, wash: wash, increasedContrast: true) == nil)
  }

  @Test("the dark ink applies only on a wash in the dark appearance")
  func darkInkScope() {
    #expect(WashInk.drawsDarkInk(colorScheme: .dark, isOnWash: true))
    #expect(!WashInk.drawsDarkInk(colorScheme: .light, isOnWash: true))
    #expect(!WashInk.drawsDarkInk(colorScheme: .dark, isOnWash: false))
  }
}
