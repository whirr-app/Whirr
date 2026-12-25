import DesignSystem
import SwiftUI
import TipKit

/// How the player's overflow tips draw, in the app's neutral ink. TipKit's default drew the icon
/// in system blue and the message in a faint secondary over the popover's glass, both hard to read
/// on the player. Here the icon takes `AppChrome.tint`, the title and message full primary text,
/// and an action the app's primary capsule.
struct PlayerTipViewStyle: TipViewStyle {
  func makeBody(configuration: Configuration) -> some View {
    VStack(alignment: .leading, spacing: WhirrSpacing.small) {
      HStack(alignment: .top, spacing: WhirrSpacing.small) {
        configuration.image?
          .font(WhirrTypeToken.title.font)
          .foregroundStyle(AppChrome.tint)
        VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
          configuration.title?
            .font(WhirrTypeToken.headline.font)
          configuration.message?
            .font(WhirrTypeToken.subheadline.font)
        }
        .foregroundStyle(WhirrColorToken.textPrimary.color)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        Button("Close", systemImage: "xmark") {
          configuration.tip.invalidate(reason: .tipClosed)
        }
        .labelStyle(.iconOnly)
        .font(WhirrTypeToken.subheadline.font.weight(.semibold))
        .foregroundStyle(WhirrColorToken.textSecondary.color)
        .buttonStyle(.plain)
      }
      ForEach(configuration.actions) { action in
        Button(action: action.handler) {
          action.label().frame(maxWidth: .infinity)
        }
        .appPrimaryCapsule()
      }
    }
    .padding(WhirrSpacing.medium)
  }
}
