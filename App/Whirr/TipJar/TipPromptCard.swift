import AppModel
import DesignSystem
import SwiftUI

/// Home's tip card. Inline, never modal; any answer is final for its stage. "Leave a Tip" opens the
/// Tip Jar in a sheet and answers the card when the sheet closes, so the card stays under it.
struct TipPromptCard: View {
  let store: TipJarStore
  let stage: TipPromptStage
  let horizontalInset: CGFloat
  let onAnswer: (TipPromptAnswer) -> Void

  @State private var showsTipJar = false
  /// Read here, not passed in, so a new minute saved redraws the card and not Home around it.
  @Environment(\.timeSaved) private var timeSavedSource

  var body: some View {
    VStack(alignment: .leading, spacing: WhirrSpacing.medium) {
      HStack(alignment: .top, spacing: WhirrSpacing.small) {
        Image(systemName: "heart.fill")
          .font(.system(size: 17, weight: .semibold))
          .foregroundStyle(.white)
          .frame(width: 36, height: 36)
          .background(AppChrome.brandTint.gradient, in: Circle())
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
          Text(TipPromptCopy.title(for: stage))
            .font(WhirrTypeToken.headline.font)
            .accessibilityAddTraits(.isHeader)
          Group {
            if let saved = TipPromptCopy.savedLine(timeSavedSource?.totals ?? .zero) {
              Text(saved)
            }
            Text(TipPromptCopy.goal)
          }
          .font(WhirrTypeToken.subheadline.font)
          .foregroundStyle(WhirrColorToken.textSecondary.color)
          .fixedSize(horizontal: false, vertical: true)
        }
      }
      buttons
    }
    .padding(WhirrSpacing.medium)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      AppChrome.brandTint.opacity(0.08),
      in: RoundedRectangle(
        cornerRadius: EditorialCardSurfaceModifier.cornerRadius, style: .continuous)
    )
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier(HomeAccessibilityID.tipPrompt)
    .padding(.horizontal, horizontalInset)
    .sheet(isPresented: $showsTipJar, onDismiss: { onAnswer(.leaveTip) }, content: tipJarSheet)
  }

  private func tipJarSheet() -> some View {
    NavigationStack {
      TipJarView(store: store)
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") { showsTipJar = false }
          }
        }
    }
    .adaptiveSheetPresentation(role: .form)
  }

  private var buttons: some View {
    VStack(alignment: .leading, spacing: WhirrSpacing.xSmall) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: WhirrSpacing.small) { mainButtons }
        VStack(alignment: .leading, spacing: WhirrSpacing.small) { mainButtons }
      }
      if stage == .first {
        Button(TipPromptCopy.dontAskAgain) { onAnswer(.dontAskAgain) }
          .buttonStyle(.borderless)
          .font(WhirrTypeToken.caption.font)
          .foregroundStyle(WhirrColorToken.textSecondary.color)
          .frame(minHeight: WhirrMetric.minimumTouchTarget)
      }
    }
  }

  @ViewBuilder
  private var mainButtons: some View {
    Button(TipPromptCopy.leaveTip) { showsTipJar = true }
      .appPrimaryCapsule()
      .controlSize(.large)
    Button(stage == .first ? TipPromptCopy.notNow : TipPromptCopy.noThanks) { onAnswer(.notNow) }
      .buttonStyle(.bordered)
      .buttonBorderShape(.capsule)
      .controlSize(.large)
      .tint(WhirrColorToken.textPrimary.color)
  }
}
