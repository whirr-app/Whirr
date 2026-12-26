import DesignSystem
import SwiftUI

/// The progress a Listen or Read capsule carries on a title with both formats: the part already
/// listened to or read is a shade of the capsule's own fill, from the leading edge.
///
/// `.glassProminent` draws its tint as one flat colour (a gradient tint renders as its base)
/// and anything layered on its label stops at the style's content insets, so
/// these two capsules leave glass for `ItemDetailProgressCapsuleStyle`. Both shades
/// are opaque and the label is never covered, so its ink only has to clear AA on both, which
/// `colors(for:)` guarantees.
enum ItemDetailPillProgressFill {
  /// Match the visible step between the two fills regardless of the cover's brightness.
  static let progressContrast = 1.55

  /// The page's own floor for ink on an action fill.
  static let minimumInkContrast: Double = 4.5

  /// `from` carried `amount` of the way toward `to`, opaque.
  static func blend(_ from: WhirrRGBColor, toward to: WhirrRGBColor, by amount: Double)
    -> WhirrRGBColor
  {
    func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * amount }
    return WhirrRGBColor(mix(from.red, to.red), mix(from.green, to.green), mix(from.blue, to.blue))
  }

  /// A fixed blend is barely visible on black. Solve for contrast first, then move the
  /// label away from the shade if the page colour no longer clears AA on the filled part.
  static func colors(for pair: WhirrAccentPair) -> (shade: WhirrRGBColor, ink: WhirrRGBColor) {
    let amount = nonTextContrastOpacity(
      foreground: pair.ink, over: pair.fill, minimumRatio: progressContrast)
    let shade = blend(pair.fill, toward: pair.ink, by: amount)
    let ink = nonTextContrastColor(
      preferred: pair.ink, on: shade, minimumRatio: minimumInkContrast)
    return (shade, ink)
  }

  /// The capsule's fill: the shade up to `fraction`, the plain fill after it, with a hard edge
  /// (two stops at one location). `UnitPoint.leading` is a fixed point, so the ends swap for a
  /// right-to-left layout.
  static func gradient(
    base: Color, shade: Color, fraction: Double, layoutDirection: LayoutDirection
  ) -> LinearGradient {
    let clamped = min(max(fraction, 0), 1)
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
    let colors = ItemDetailPillProgressFill.colors(for: accentFill)
    return configuration.label
      .padding(.vertical, Self.verticalInset)
      .padding(.horizontal, Self.horizontalInset)
      .foregroundStyle(fraction > 0 ? colors.ink.color : accentFill.ink.color)
      .background(
        Capsule().fill(
          ItemDetailPillProgressFill.gradient(
            base: accentFill.fill.color, shade: colors.shade.color,
            fraction: fraction, layoutDirection: layoutDirection))
      )
      .contentShape(Capsule())
      .scaleEffect(configuration.isPressed ? 0.97 : 1)
      .opacity(configuration.isPressed ? 0.88 : 1)
      .animation(.snappy(duration: 0.18), value: configuration.isPressed)
  }
}
