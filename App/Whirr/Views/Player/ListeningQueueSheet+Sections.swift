import AppModel
import DesignSystem
import SwiftUI

/// The sectioned form of the queue, used whenever something sits beside it: an active smart list
/// run above (ADR 0016) or the Next in Series suggestion below. The queue's non-row states sit in
/// its own section as a single row, so neither neighbour is hidden by them.
extension ListeningQueueSheet {
  func sectionedList(_ layout: ListeningQueueSheetPresentation.Layout) -> some View {
    List {
      if let run = layout.runSection {
        runSection(run)
      }
      queueSection(layout.content, header: layout.queueHeader)
      if let series = layout.seriesSection {
        seriesSection(series)
      }
    }
    .listStyle(.plain)
    .scrollContentBackground(style == .inline ? .hidden : .automatic)
    .contentMargins(.horizontal, style == .inline ? WhirrSpacing.xSmall : 0, for: .scrollContent)
    .accessibilityIdentifier(PlayerAccessibilityID.queueList)
  }

  private func runSection(_ run: ListeningQueueSheetPresentation.RunSection) -> some View {
    Section {
      ForEach(run.rows) { row in
        textRow(title: row.title, subtitle: row.subtitle)
          .accessibilityElement(children: .combine)
      }
      if let emptyMessage = run.emptyMessage {
        Text(emptyMessage).font(WhirrTypeToken.caption.font)
          .foregroundStyle(WhirrMetadataProminence.queueRowLabel.adaptiveStyle)
      }
      Button(run.stopLabel, role: .destructive) {
        Task { await smartListRun?.stop() }
      }
      .accessibilityHint(run.stopHint)
      .accessibilityIdentifier(PlayerAccessibilityID.queueStopSmartList)
    } header: {
      Text(run.header)
    }
    .listRowBackground(rowBackground)
  }

  /// The queue's header is shown only with a run, where it says the queue plays after the list.
  @ViewBuilder private func queueSection(
    _ content: ListeningQueueSheetPresentation.Content, header: String?
  ) -> some View {
    if let header {
      Section {
        queueSectionRows(content)
      } header: {
        Text(header)
      }
      .listRowBackground(rowBackground)
    } else {
      Section {
        queueSectionRows(content)
      }
      .listRowBackground(rowBackground)
    }
  }

  @ViewBuilder private func queueSectionRows(
    _ content: ListeningQueueSheetPresentation.Content
  ) -> some View {
    switch content {
    case .loading:
      LoadingStateView(message: ListeningQueueModel.State.loading.copyText)
        .frame(maxWidth: .infinity)
    case .empty:
      EmptyStateView(
        title: ListeningQueueSheetPresentation.emptyTitle,
        message: ListeningQueueSheetPresentation.emptyMessage,
        systemImage: ListeningQueueSheetPresentation.emptySymbol
      )
      .frame(maxWidth: .infinity)
    case .cleared:
      clearedBanner
    case .rows:
      queueRows(ListeningQueueViewPresentation.rows(model.items))
    }
  }

  /// Text only, like the run rows, with no swipe or reorder: it is an offer, not a queued row. The
  /// add goes through `edit`, so it taps like any other queue edit.
  private func seriesSection(_ series: ListeningQueueSheetPresentation.SeriesSection) -> some View {
    Section {
      HStack(spacing: WhirrSpacing.small) {
        textRow(title: series.title, subtitle: series.subtitle)
          .accessibilityElement(children: .combine)
        Spacer(minLength: 0)
        Button {
          edit { await model.append(identity: series.identity) }
        } label: {
          Image(systemName: ListeningQueueSheetPresentation.seriesAddSymbol)
            .font(WhirrTypeToken.title.font)
            .foregroundStyle(WhirrMetadataProminence.queueRowLabel.adaptiveStyle)
            .frame(
              minWidth: WhirrMetric.minimumTouchTarget, minHeight: WhirrMetric.minimumTouchTarget)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(series.addLabel)
        .accessibilityHint(series.addHint)
      }
      .accessibilityIdentifier(PlayerAccessibilityID.queueSeriesSuggestion)
    } header: {
      Text(series.header)
    }
    .listRowBackground(rowBackground)
  }

  private func textRow(title: String, subtitle: String) -> some View {
    VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
      Text(title).font(WhirrTypeToken.body.font).lineLimit(2)
      Text(subtitle).font(WhirrTypeToken.caption.font)
        .foregroundStyle(WhirrMetadataProminence.queueRowSubtitle.adaptiveStyle)
    }
  }
}
