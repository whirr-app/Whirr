import AppModel
import DesignSystem
import SwiftUI

struct SetupBrandHeader: View {
  let title: String

  var body: some View {
    VStack(spacing: WhirrSpacing.small) {
      Image("AppLogo")
        .resizable()
        .scaledToFit()
        .frame(width: 76, height: 76)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
          RoundedRectangle(cornerRadius: 18, style: .continuous)
            .stroke(.white.opacity(0.2), lineWidth: 0.5)
        }
        .shadow(color: Color.black.opacity(0.18), radius: 14, y: 8)
        .accessibilityHidden(true)

      Text(title)
        .accessibilityAddTraits(.isHeader)
        .font(.title.weight(.bold))
        .tracking(-0.6)
        .multilineTextAlignment(.center)
    }
  }
}

struct SetupWelcomeView: View {
  let connect: () -> Void
  let openPodcasts: () async -> Bool

  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var entering = false
  @State private var failed = false

  var body: some View {
    ScrollView {
      VStack(spacing: WhirrSpacing.xLarge) {
        SetupBrandHeader(title: SetupFlowCopy.welcomeTitle)
        WelcomeChoices {
          choice(
            title: SetupFlowCopy.serverTitle, detail: SetupFlowCopy.serverDetail,
            icon: "books.vertical", action: { if !entering { connect() } }
          )
          .accessibilityIdentifier("setup.connectAudiobookshelf")
          choice(
            title: SetupFlowCopy.podcastsOnlyButton, detail: SetupFlowCopy.podcastsDetail,
            icon: "antenna.radiowaves.left.and.right", busy: entering, action: startPodcasts
          )
          .accessibilityIdentifier("setup.usePodcastsOnly")
        }
        .disabled(entering)

        Text(SetupFlowCopy.welcomeFooter)
          .font(.subheadline)
          .foregroundStyle(WhirrColorToken.textSecondary.color)
          .multilineTextAlignment(.center)
          .padding(.horizontal, WhirrSpacing.small)
      }
      .frame(maxWidth: 480)
      .padding(.horizontal, WhirrSpacing.medium)
      .padding(.vertical, WhirrSpacing.xLarge)
      .frame(maxWidth: .infinity)
    }
    .defaultScrollAnchor(.center, for: .alignment)
    .scrollBounceBehavior(.basedOnSize)
    .alert(SetupFlowCopy.podcastsEntryFailed, isPresented: $failed) {
      Button("OK", role: .cancel) {}
    }
  }

  private func startPodcasts() {
    guard !entering else { return }
    entering = true
    Task {
      // Allow the spinner to draw before composing the podcast shell on the main actor.
      try? await Task.sleep(for: .milliseconds(50))
      if await openPodcasts() == false {
        entering = false
        failed = true
      }
    }
  }

  private func choice(
    title: String, detail: String, icon: String, busy: Bool = false, action: @escaping () -> Void
  ) -> some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: WhirrSpacing.small))
      : AnyLayout(HStackLayout(spacing: WhirrSpacing.medium))
    return Button(action: action) {
      HStack(spacing: WhirrSpacing.xSmall) {
        layout {
          Image(systemName: icon)
            .font(.title2.weight(.medium))
            .foregroundStyle(WhirrColorToken.brandInk.color)
            .frame(width: 46, height: 46)
            .background(AppChrome.brandTint.opacity(0.13), in: Circle())
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
            Text(title)
              .font(.headline)
            Text(detail)
              .font(.subheadline)
              .foregroundStyle(WhirrColorToken.textSecondary.color)
          }
          .multilineTextAlignment(.leading)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        if busy {
          ProgressView()
        } else {
          Image(systemName: "chevron.right")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
      }
      .padding(WhirrSpacing.medium)
      .frame(minHeight: WhirrMetric.minimumTouchTarget, maxHeight: .infinity)
      .background(
        Color(uiColor: .secondarySystemGroupedBackground),
        in: RoundedRectangle(cornerRadius: 22, style: .continuous)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(title)
    .accessibilityValue(busy ? "Opening" : detail)
  }
}

/// Match the taller choice at the current width, even when one description wraps first.
struct WelcomeChoices: Layout {
  func sizeThatFits(
    proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) -> CGSize {
    let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
    let row = ProposedViewSize(width: width, height: nil)
    let height = subviews.map { $0.sizeThatFits(row).height }.max() ?? 0
    return CGSize(width: width, height: 2 * height + WhirrSpacing.small)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    let height = (bounds.height - WhirrSpacing.small) / 2
    for (index, row) in subviews.enumerated() {
      let y = bounds.minY + CGFloat(index) * (height + WhirrSpacing.small)
      row.place(
        at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
        proposal: ProposedViewSize(width: bounds.width, height: height))
    }
  }
}
