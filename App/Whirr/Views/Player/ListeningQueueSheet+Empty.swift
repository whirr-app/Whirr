import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI

/// The empty and cleared panels: a short editorial panel in the sheet and the tab, the
/// stock symbol state in the player. The one suggestion, when there is one, is the Next in Series
/// section below it; a shelf of suggestions would make the empty queue look fuller than the queue
/// does.
extension ListeningQueueSheet {
  @ViewBuilder var emptyPanel: some View {
    if ListeningQueueSheetPresentation.usesSymbolEmptyState(style: style) {
      ContentUnavailableView {
        Label(ListeningQueueSheetPresentation.emptyTitle, systemImage: ListeningQueueSheetPresentation.emptySymbol)
      } description: {
        Text(ListeningQueueSheetPresentation.emptyMessage(style: style))
          .foregroundStyle(Color.primary)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      editorialEmptyPanel
    }
  }

  private var editorialEmptyPanel: some View {
    VStack(alignment: .leading, spacing: WhirrSpacing.small) {
      panel(
        title: ListeningQueueSheetPresentation.emptyTitle,
        message: ListeningQueueSheetPresentation.emptyMessage(style: style))
      if ListeningQueueSheetPresentation.offersBrowseAction(style: style), let onBrowseEpisodes {
        Button(ListeningQueueSheetPresentation.browseLatestLabel, action: onBrowseEpisodes)
          .buttonStyle(.bordered)
          .frame(minHeight: WhirrMetric.minimumTouchTarget)
          .accessibilityHint(ListeningQueueSheetPresentation.browseLatestHint)
      }
    }
  }

  /// The sheet stays open after Clear and offers the restore in place. VoiceOver focus moves to
  /// Undo once, when the panel appears, and is never re-asserted, so a playback update behind the
  /// sheet cannot make it interrupt repeatedly.
  var clearedBanner: some View {
    VStack(alignment: .leading, spacing: WhirrSpacing.small) {
      panel(title: ListeningQueueSheetPresentation.clearedTitle, message: nil)
      Button(ListeningQueueSheetPresentation.undoLabel) {
        Task { await model.undoClear() }
      }
      .buttonStyle(.bordered)
      .frame(minWidth: WhirrMetric.minimumTouchTarget, minHeight: WhirrMetric.minimumTouchTarget)
      .accessibilityHint(ListeningQueueSheetPresentation.undoHint)
      .accessibilityFocused($isUndoFocused)
      .accessibilityIdentifier(PlayerAccessibilityID.queueUndo)
    }
    .padding(.horizontal, WhirrSpacing.large)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .onAppear { isUndoFocused = true }
  }

  private func panel(title: String, message: String?) -> some View {
    VStack(alignment: .leading, spacing: WhirrSpacing.xSmall) {
      Text(title)
        .font(WhirrTypeToken.title.font)
        .accessibilityAddTraits(.isHeader)
      if let message {
        Text(message)
          .font(WhirrTypeToken.body.font)
          .foregroundStyle(WhirrMetadataProminence.queueRowSubtitle.adaptiveStyle)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(.vertical, WhirrSpacing.large)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
