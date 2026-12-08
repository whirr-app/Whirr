import AppModel
import DesignSystem
import SwiftUI

/// Pick-up's progress and outcome over the page: a glass capsule
/// under the top bar. Finding shows a spinner; a missing speech model offers the download; the
/// pick-up offer offers Go There; any other outcome can be dismissed.
struct ReaderPickUpBanner: View {
  let status: ReaderPickUpStatus
  /// How far the audio is past the page, named on the offer.
  let gap: Double?
  let onInstall: () -> Void
  let onGoThere: () -> Void
  let onDismiss: () -> Void

  private var isWorking: Bool {
    switch status {
    case .finding, .installingAsset: true
    case .notFound, .needsAsset, .noRecogniser, .failed, .offered, .alreadyPast: false
    }
  }

  /// The banner's action, when its status has one.
  private var action: (title: String, perform: () -> Void)? {
    switch status {
    case .needsAsset: (ReaderCopy.pickUpDownloadModel, onInstall)
    case .offered: (ReaderCopy.pickUpGoThere, onGoThere)
    default: nil
    }
  }

  var body: some View {
    GlassContainer(in: Capsule()) {
      HStack(spacing: 10) {
        if isWorking { ProgressView() }
        Text(ReaderCopy.pickUpMessage(status, gap: gap))
          .font(WhirrTypeToken.subheadline.font)
          .multilineTextAlignment(.leading)
          .fixedSize(horizontal: false, vertical: true)
        if let action {
          Button(action.title, action: action.perform)
            .font(WhirrTypeToken.subheadline.font.weight(.semibold))
        }
        if isWorking == false {
          Button(action: onDismiss) {
            Image(systemName: "xmark")
              .font(WhirrTypeToken.caption.font.weight(.semibold))
              .foregroundStyle(.secondary)
              .frame(minWidth: 44, minHeight: 44)
              .contentShape(Rectangle())
          }
          .accessibilityLabel(ReaderCopy.pickUpDismiss)
        }
      }
      .buttonStyle(.plain)
      .padding(.leading, 18)
      .padding(.trailing, isWorking ? 18 : 4)
      .frame(minHeight: 44)
      .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
    .padding(.horizontal, 16)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier(ReaderAccessibilityID.pickUpBanner)
    .onAppear {
      AccessibilityNotification.Announcement(ReaderCopy.pickUpMessage(status, gap: gap)).post()
    }
    .onChange(of: status) { _, status in
      AccessibilityNotification.Announcement(ReaderCopy.pickUpMessage(status, gap: gap)).post()
    }
  }
}
