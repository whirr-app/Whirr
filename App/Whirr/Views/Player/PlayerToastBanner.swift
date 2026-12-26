import DesignSystem
import SwiftUI

/// The capsule transient notes share (sleep-timer restart, bookmark saved, episodes archived): a
/// glyph in a soft disc, one or two lines of copy (or a one-line title over a secondary detail),
/// and an optional trailing action. Layout only; the caller owns when it shows, and in the
/// expanded player `PlayerToastStack` owns where.
struct PlayerToastBanner<Trailing: View>: View {
  let systemImage: String
  let message: String
  /// A secondary line under the message. With one, the message keeps to a single line.
  var detail: String?
  let trailing: Trailing

  init(
    systemImage: String, message: String, detail: String? = nil, @ViewBuilder trailing: () -> Trailing
  ) {
    self.systemImage = systemImage
    self.message = message
    self.detail = detail
    self.trailing = trailing()
  }

  var body: some View {
    HStack(spacing: WhirrSpacing.small) {
      Image(systemName: systemImage)
        .font(WhirrTypeToken.headline.font)
        .frame(width: PlayerToastMetrics.glyphDiscSize, height: PlayerToastMetrics.glyphDiscSize)
        .background(.primary.opacity(0.08), in: Circle())
        .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: 0) {
        Text(message)
          .font(WhirrTypeToken.body.font.weight(.semibold))
          .lineLimit(detail == nil ? 2 : 1)
        if let detail {
          Text(detail)
            .font(WhirrTypeToken.subheadline.font)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }

      trailing
    }
    .padding(.horizontal, WhirrSpacing.medium)
    .padding(.vertical, WhirrSpacing.xSmall)
    .frame(minHeight: WhirrMetric.minimumTouchTarget)
    .glassEffect(.regular, in: .capsule)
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
