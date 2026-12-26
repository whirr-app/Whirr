import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI

/// The sectioned form of the queue, used whenever something sits beside it: Now Playing and the
/// hand-off line above, an active smart list run (ADR 0016), or the Next in Series suggestion below. The queue's non-row states sit in
/// its own section as a single row, so neither neighbour is hidden by them.
extension ListeningQueueSheet {
  func sectionedList(_ layout: ListeningQueueSheetPresentation.Layout, split: Bool = false) -> some View {
    List {
      leadingSection(split: split)
      if let run = layout.runSection {
        runSection(run)
      }
      queueSection(layout.content, header: layout.queueHeader)
      if let series = layout.seriesSection {
        seriesSection(series)
      }
    }
    .listStyle(.plain)
    .scrollContentBackground(.hidden)
    .contentMargins(.horizontal, style == .inline ? WhirrSpacing.xSmall : 0, for: .scrollContent)
    .accessibilityIdentifier(PlayerAccessibilityID.queueList)
  }

  /// The run's episodes, with covers but muted, and with no handle or swipe: the list, not the
  /// listener, orders them (ADR 0016). Stop is in the toolbar's ⋯.
  private func runSection(_ run: ListeningQueueSheetPresentation.RunSection) -> some View {
    Section {
      ForEach(run.rows) { row in
        HStack(spacing: WhirrSpacing.small) {
          CoverImageView(
            itemID: row.itemID, title: row.title, displaySize: PlayerMetric.queueRowCoverSize,
            client: coverClient, source: followedShowArtworkSources?.source(for: row.itemID),
            role: .libraryThumbnail, revision: .unversioned
          )
          .frame(width: PlayerMetric.queueRowCoverSize, height: PlayerMetric.queueRowCoverSize)
          .opacity(ListeningQueueSheetPresentation.runCoverOpacity)
          .accessibilityHidden(true)
          textRow(title: row.title, subtitle: row.subtitle, isMuted: true)
        }
        .accessibilityElement(children: .combine)
      }
      if let emptyMessage = run.emptyMessage {
        Text(emptyMessage).font(WhirrTypeToken.caption.font)
          .foregroundStyle(WhirrMetadataProminence.queueRowLabel.adaptiveStyle)
      }
    } header: {
      Text(run.header)
    }
    .listRowBackground(rowBackground)
  }

  /// The queue's header is shown only with a run, where it says the queue plays after the list.
  ///
  /// The rows and the non-row states are separate sections, never one section whose content swaps.
  /// Removing the last row then deletes that row's section and inserts the state's: a section
  /// that went from one row to a different single row mid-animation is how removing the last
  /// queued item crashed UICollectionView's item-count check.
  @ViewBuilder private func queueSection(
    _ content: ListeningQueueSheetPresentation.Content, header: String?
  ) -> some View {
    if content == .rows {
      queueSection(header: header) {
        queueRows(ListeningQueueViewPresentation.rows(model.items))
      }
    } else {
      queueSection(header: header) {
        queueStateRow(content)
      }
    }
  }

  @ViewBuilder private func queueSection(
    header: String?, @ViewBuilder rows: () -> some View
  ) -> some View {
    if let header {
      Section {
        rows()
      } header: {
        Text(header)
      }
      .listRowBackground(rowBackground)
    } else {
      Section {
        rows()
      }
      .listRowBackground(rowBackground)
    }
  }

  /// The queue's single non-row state: loading, empty or cleared.
  @ViewBuilder private func queueStateRow(
    _ content: ListeningQueueSheetPresentation.Content
  ) -> some View {
    switch content {
    case .loading:
      LoadingStateView(message: ListeningQueueModel.State.loading.copyText)
        .frame(maxWidth: .infinity)
    case .empty:
      emptyPanel
    case .cleared:
      clearedBanner
    case .rows:
      EmptyView()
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

  private func textRow(title: String, subtitle: String, isMuted: Bool = false) -> some View {
    VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
      Text(title).font(WhirrTypeToken.body.font).lineLimit(2)
        .foregroundStyle(
          isMuted
            ? WhirrMetadataProminence.queueRowSubtitle.adaptiveStyle
            : AnyShapeStyle(HierarchicalShapeStyle.primary))
      Text(subtitle).font(WhirrTypeToken.caption.font)
        .foregroundStyle(WhirrMetadataProminence.queueRowSubtitle.adaptiveStyle)
    }
  }
}
