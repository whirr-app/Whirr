import DesignSystem
import SwiftUI

/// The progress a Listen or Read capsule carries on a title with both formats: the part already
/// listened to or read is a shade of the capsule's own fill, from the leading edge.
///
/// `.glassProminent` draws its tint as one flat colour (a gradient tint renders as its base, seen in
/// the DF.0 spike), and anything layered on its label stops at the style's content insets, so
/// these two capsules leave glass for `ItemDetailProgressCapsuleStyle`. Both shades
/// are opaque and the label is never covered, so its ink only has to clear AA on both, which
/// `shade(for:)` guarantees.
enum ItemDetailPillProgressFill {
  /// How far the progress shade travels from the capsule fill toward its ink. Enough to read as a
  /// filled part of the same capsule, little enough that the ink still clears AA on it.
  static let rung: Double = 0.18

  /// The page's own floor for ink on an action fill.
  static let minimumInkContrast: Double = 4.5

  /// `from` carried `amount` of the way toward `to`, opaque.
  static func blend(_ from: WhirrRGBColor, toward to: WhirrRGBColor, by amount: Double)
    -> WhirrRGBColor
  {
    func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * amount }
    return WhirrRGBColor(mix(from.red, to.red), mix(from.green, to.green), mix(from.blue, to.blue))
  }

  /// The progress shade: `rung` toward the ink, stepped back where a fill already near the AA
  /// floor would drop the ink below it.
  static func shade(for pair: WhirrAccentPair) -> WhirrRGBColor {
    var amount = rung
    while amount > 0 {
      let candidate = blend(pair.fill, toward: pair.ink, by: amount)
      if contrastRatio(candidate, pair.ink) >= minimumInkContrast { return candidate }
      amount -= 0.01
    }
    return pair.fill
  }

  /// The capsule's fill: the shade up to `fraction`, the plain fill after it, with a hard edge
  /// (two stops at one location). `UnitPoint.leading` is a fixed point, so the ends swap for a
  /// right-to-left layout.
  static func gradient(
    for pair: WhirrAccentPair, fraction: Double, layoutDirection: LayoutDirection
  ) -> LinearGradient {
    let clamped = min(max(fraction, 0), 1)
    let shade = shade(for: pair).color
    let base = pair.fill.color
    let isRightToLeft = layoutDirection == .rightToLeft
    return LinearGradient(
      stops: [
        .init(color: shade, location: 0),
        .init(color: shade, location: clamped),
        .init(color: base, location: clamped),
        .init(color: base, location: 1),
      ],
      startPoint: isRightToLeft ? .trailing : .leading,
      endPoint: isRightToLeft ? .leading : .trailing)
  }
}

/// The Listen and Read capsules on a title with both formats, in place of `.glassProminent`: an
/// opaque capsule carrying `ItemDetailPillProgressFill`'s two shades, at the glass capsule's height
/// so the row's three controls still line up.
struct ItemDetailProgressCapsuleStyle: ButtonStyle {
  let accentFill: WhirrAccentPair
  /// Zero for a format not yet started: the capsule is then its plain fill.
  let fraction: Double
  let layoutDirection: LayoutDirection

  /// The padding `.glassProminent` puts around a 44 pt label, measured on iOS 27 (a 57 pt
  /// capsule beside the 58 pt Chapters disc), so the custom capsules keep the glass row's height.
  static let verticalInset: CGFloat = 7
  static let horizontalInset: CGFloat = WhirrSpacing.small

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .padding(.vertical, Self.verticalInset)
      .padding(.horizontal, Self.horizontalInset)
      .foregroundStyle(accentFill.ink.color)
      .background(
        Capsule().fill(
          ItemDetailPillProgressFill.gradient(
            for: accentFill, fraction: fraction, layoutDirection: layoutDirection))
      )
      .contentShape(Capsule())
      .scaleEffect(configuration.isPressed ? 0.97 : 1)
      .opacity(configuration.isPressed ? 0.88 : 1)
      .animation(.snappy(duration: 0.18), value: configuration.isPressed)
  }
}
