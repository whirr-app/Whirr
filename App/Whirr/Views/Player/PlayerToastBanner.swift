import DesignSystem
import SwiftUI

/// The capsule transient notes share (sleep-timer restart, bookmark saved, episodes archived): a
/// glyph in a soft disc, one or two lines of copy, and an optional trailing action. Layout only;
/// the caller owns when it shows, and in the expanded player `PlayerToastStack` owns where.
struct PlayerToastBanner<Trailing: View>: View {
  let systemImage: String
  let message: String
  let trailing: Trailing

  init(systemImage: String, message: String, @ViewBuilder trailing: () -> Trailing) {
    self.systemImage = systemImage
    self.message = message
    self.trailing = trailing()
  }

  var body: some View {
    HStack(spacing: WhirrSpacing.small) {
      Image(systemName: systemImage)
        .font(WhirrTypeToken.headline.font)
        .frame(width: PlayerToastMetrics.glyphDiscSize, height: PlayerToastMetrics.glyphDiscSize)
        .background(.primary.opacity(0.08), in: Circle())
        .accessibilityHidden(true)

      Text(message)
        .font(WhirrTypeToken.body.font.weight(.semibold))
        .lineLimit(2)

      trailing
    }
    .padding(.horizontal, WhirrSpacing.medium)
    .padding(.vertical, WhirrSpacing.xSmall)
    .frame(minHeight: WhirrMetric.minimumTouchTarget)
    .background(.regularMaterial, in: Capsule())
    .overlay {
      Capsule().stroke(.primary.opacity(0.1), lineWidth: 0.5)
    }
    .shadow(color: .black.opacity(0.16), radius: 12, y: 5)
  }
}

extension PlayerToastBanner where Trailing == EmptyView {
  init(systemImage: String, message: String) {
    self.init(systemImage: systemImage, message: message) { EmptyView() }
  }
}

enum PlayerToastMetrics {
  static let glyphDiscSize: CGFloat = 28
  /// Between two toasts that are up at once, so they stack rather than overlap.
  static let stackSpacing: CGFloat = WhirrSpacing.small
}
