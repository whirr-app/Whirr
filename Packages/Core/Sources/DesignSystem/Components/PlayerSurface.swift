import SwiftUI

/// The shared translucent card treatment used by player overlays.
public enum PlayerSurfaceMetrics {
  /// The dark-canvas card. Kept as the named defaults because dark is the player's usual canvas.
  public static let fillOpacity = 0.055
  public static let cornerRadius: CGFloat = 20
  public static let strokeOpacity = 0.08
  public static let strokeLineWidth: CGFloat = 0.5
  /// A pale ambient canvas (Light appearance, pale artwork) is light: a white wash would vanish
  /// into it, so the card darkens instead. Black reads stronger than white at the same alpha.
  public static let lightFillOpacity = 0.045
  public static let lightStrokeOpacity = 0.1

  /// The card's ink. Follows the scheme the player pins from its canvas, not the device's.
  public static func ink(for colorScheme: ColorScheme) -> Color {
    colorScheme == .dark ? .white : .black
  }

  public static func fillOpacity(for colorScheme: ColorScheme) -> Double {
    colorScheme == .dark ? fillOpacity : lightFillOpacity
  }

  public static func strokeOpacity(for colorScheme: ColorScheme) -> Double {
    colorScheme == .dark ? strokeOpacity : lightStrokeOpacity
  }
}

public struct PlayerSurface<Content: View>: View {
  private let content: Content
  @Environment(\.colorScheme) private var colorScheme

  public init(@ViewBuilder content: () -> Content) {
    self.content = content()
  }

  public var body: some View {
    let ink = PlayerSurfaceMetrics.ink(for: colorScheme)
    content
      .background(
        ink.opacity(PlayerSurfaceMetrics.fillOpacity(for: colorScheme)),
        in: RoundedRectangle(cornerRadius: PlayerSurfaceMetrics.cornerRadius, style: .continuous)
      )
      .overlay {
        RoundedRectangle(cornerRadius: PlayerSurfaceMetrics.cornerRadius, style: .continuous)
          .stroke(
            ink.opacity(PlayerSurfaceMetrics.strokeOpacity(for: colorScheme)),
            lineWidth: PlayerSurfaceMetrics.strokeLineWidth)
      }
  }
}
