import AppModel
import DesignSystem
import SwiftUI

/// The Library's offer to show downloaded items only while the device has no network path.
///
/// Its own view so that connectivity and download-presence changes invalidate this row alone, not
/// the catalogue around it. Renders nothing unless `OfflineDownloadedPromptPolicy` allows it.
struct LibraryOfflinePrompt: View {
  let prompt: OfflineDownloadedPromptModel
  let mode: LibraryBrowsePresentation.Mode
  let isSelecting: Bool
  let downloadStatus: DownloadStatusStore
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    if Self.isVisible(
      isOffered: prompt.isOffered, mode: mode, isSelecting: isSelecting,
      hasCompletedDownload: downloadStatus.hasCompletedDownload)
    {
      capsule
        .transition(.opacity)
    }
  }

  /// Collections lists collections, not titles, so the Downloaded filter does not apply there.
  static func isVisible(
    isOffered: Bool, mode: LibraryBrowsePresentation.Mode, isSelecting: Bool,
    hasCompletedDownload: Bool?
  ) -> Bool {
    OfflineDownloadedPromptPolicy.isVisible(
      isOffered: isOffered, appliesCategoriesOnly: mode == .collections, isSelecting: isSelecting,
      hasCompletedDownload: hasCompletedDownload)
  }

  /// A plain line under the mode chips, inset to them: the state, the offer as a text button, and
  /// a dismiss. No fill, so it reads as a note on the list rather than another control strip.
  private var capsule: some View {
    HStack(spacing: WhirrSpacing.small) {
      Text(OfflineDownloadedPromptCopy.message)
        .font(.subheadline)
        .foregroundStyle(WhirrColorToken.textSecondary.color)
        .lineLimit(1)
      Spacer(minLength: 0)
      Button(OfflineDownloadedPromptCopy.actionTitle) {
        withAnimation(reduceMotion ? nil : .default) { prompt.showDownloaded() }
      }
      .font(.subheadline.weight(.semibold))
      .buttonStyle(.borderless)
      .lineLimit(1)
      .fixedSize()
      .accessibilityIdentifier(LibraryAccessibilityID.offlinePromptShowDownloaded)
      Button {
        withAnimation(reduceMotion ? nil : .default) { prompt.dismiss() }
      } label: {
        Image(systemName: "xmark")
          .font(.footnote.weight(.semibold))
          .foregroundStyle(WhirrColorToken.textSecondary.color)
          .frame(width: WhirrMetric.minimumTouchTarget, height: WhirrMetric.minimumTouchTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.borderless)
      .accessibilityLabel(OfflineDownloadedPromptCopy.dismissLabel)
      .accessibilityIdentifier(LibraryAccessibilityID.offlinePromptDismiss)
    }
    .padding(.leading, WhirrSpacing.medium)
    .padding(.trailing, WhirrSpacing.xSmall)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier(LibraryAccessibilityID.offlinePrompt)
  }
}
