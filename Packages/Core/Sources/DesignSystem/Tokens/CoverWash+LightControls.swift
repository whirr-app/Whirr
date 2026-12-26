import SwiftUI

/// The light wash's own secondary ink and control fill.
///
/// The neutral grey token is a cool slate. It measures well on every light wash, but on a warm one
/// it reads as dirt rather than as a quieter line, and the translucent system fill under chips and
/// pills goes the same way. A hued wash therefore carries a dark shade of its own hue for secondary
/// copy, and a step-deeper shade of itself for controls. A wash with no hue has neither, and its
/// content keeps the shared grey.
extension CoverWash {
  /// How far below the paler of the two grounds the control fill sits, in OKLab lightness: enough
  /// to read as a shape on the page, little enough that the selected chip (the accent, at least
  /// 0.15 darker again) stays the only filled thing that reads as chosen.
  public static let lightControlFillStep = 0.07
  /// The control fill's chroma: a little more than the page carries, so the deeper shade still
  /// reads as the cover's colour rather than as a shadow of it.
  static let lightControlFillChroma: ClosedRange<Double> = 0.035...0.08
  static let lightControlFillChromaShare = 1.25

  /// Where the secondary ink starts before the contrast solve darkens it, and how much colour it
  /// keeps: enough to name the hue beside black text, not so much that copy reads as a link.
  static let lightSecondaryInkLightness = 0.47
  static let lightSecondaryInkChroma = 0.035
  /// Leave room for both ink and fill to round to 8-bit sRGB and still clear 4.5:1.
  static let lightControlTextMinimumRatio = 4.6

  /// The cover fade can be darker than the page. Allow for a background luminance of
  /// 0.25 (just below the darkest sampled fade) and shade the accent towards black.
  var lightSelectedChipFill: WhirrRGBColor? {
    guard let lightAccent else { return nil }
    return nonTextContrastColor(
      preferred: lightAccent.rgbColor, on: WhirrRGBColor(0.54, 0.54, 0.54), minimumRatio: 3.1)
  }

  /// The fill under an unselected chip and the play pill, or nil on a wash with no hue.
  public var lightControlFill: CoverWashValue? {
    guard lightAccent != nil else { return nil }
    let hue = light.oklab.hueRadians
    let lightness =
      min(light.oklabLightness, lightPage.oklabLightness) - Self.lightControlFillStep
    let chroma = min(
      max(lightPage.oklabChroma * Self.lightControlFillChromaShare, Self.lightControlFillChroma.lowerBound),
      Self.lightControlFillChroma.upperBound)
    return CoverWashValue(
      oklabLightness: lightness,
      chroma: OKLab.displayableChroma(lightness: lightness, hueRadians: hue, upTo: chroma),
      hueRadians: hue)
  }

  /// Secondary copy on this wash in the light appearance, or nil on a wash with no hue. Solved
  /// against the control fill, the darkest of the grounds it lands on, so it holds on the card and
  /// the page as well.
  public var lightSecondaryInk: CoverWashValue? {
    guard let fill = lightControlFill?.rgbColor else { return nil }
    let hue = light.oklab.hueRadians
    var lightness = Self.lightSecondaryInkLightness
    while lightness > 0 {
      let ink = CoverWashValue(
        oklabLightness: lightness,
        chroma: OKLab.displayableChroma(
          lightness: lightness, hueRadians: hue, upTo: Self.lightSecondaryInkChroma),
        hueRadians: hue)
      if contrastRatio(ink.rgbColor, fill) >= Self.lightControlTextMinimumRatio { return ink }
      lightness -= 0.005
    }
    return nil
  }

  /// A mark printed as text on the control fill (the play pill's accented label), moved only as
  /// far as AA requires. Returned unchanged on a wash with no hue, which paints no fill of its own.
  public func lightControlMark(_ mark: WhirrRGBColor) -> WhirrRGBColor {
    guard let fill = lightControlFill?.rgbColor else { return mark }
    return nonTextContrastColor(preferred: mark, on: fill, minimumRatio: Self.lightControlTextMinimumRatio)
  }
}
