import AppModel
import DesignSystem
import SwiftUI
import SyncEngine

/// The listening-history list: past sessions as days of sittings, newest first, each sitting named
/// by the chapters it covered with a bar showing where in the book it sat.
/// Tapping a sitting resumes playback from where it began
/// via `onSelectPosition`. The bar and glyph take `\.coverAccent`, which each host sets.
struct ItemDetailHistorySection: View {
  let historyModel: ItemHistoryModel?
  let book: ItemDetailHistoryBook
  let onSelectPosition: (Double) -> Void

  /// At accessibility sizes the clock would squeeze the place label beside it into a few letters.
  static func stacksClock(at size: DynamicTypeSize) -> Bool { size.isAccessibilitySize }

  @Environment(\.coverAccent) private var accent
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  /// Grouped only when the entries or the book change, never per render: grouping sorts every
  /// session and builds formatters, and an open sheet can re-render while it scrolls.
  @State private var days: [ItemDetailHistoryDay] = []

  var body: some View {
    if let historyModel {
      if historyModel.entries.isEmpty {
        EmptyStateView(
          title: "No Listening History",
          message: "Past listening sessions for this title will appear here.",
          systemImage: "calendar"
        )
      } else {
        historyList(historyModel.entries, isStale: historyModel.isStale)
      }
    } else {
      EmptyStateView(
        title: "History Unavailable",
        message: "Listening history isn't available for this title right now.",
        systemImage: "calendar"
      )
    }
  }

  private func historyList(_ entries: [ListeningHistoryEntry], isStale: Bool) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      LazyVStack(alignment: .leading, spacing: 0) {
        ForEach(days) { day in
          daySection(day)
        }
      }

      if isStale {
        Text("This list may be out of date.")
          .font(WhirrTypeToken.caption.font)
          .foregroundStyle(WhirrColorToken.textSecondary.color)
          .padding(.top, WhirrSpacing.small)
      }
    }
    .accessibilityIdentifier(ScreenAccessibilityID.itemDetailHistoryList)
    .onChange(of: DaysInput(entries: entries, book: book), initial: true) { _, input in
      days = ItemDetailHistoryPresentation.days(entries: input.entries, book: input.book)
    }
  }

  private struct DaysInput: Equatable {
    let entries: [ListeningHistoryEntry]
    let book: ItemDetailHistoryBook
  }

  private func daySection(_ day: ItemDetailHistoryDay) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(day.title)
        .font(WhirrTypeToken.subheadline.font.weight(.semibold))
        .foregroundStyle(WhirrColorToken.textSecondary.color)
        .padding(.top, WhirrSpacing.medium)
        .accessibilityAddTraits(.isHeader)
      ForEach(day.sittings) { sitting in
        sittingRow(sitting)
        if sitting.id != day.sittings.last?.id {
          Divider()
        }
      }
    }
  }

  private func sittingRow(_ sitting: ItemDetailHistorySitting) -> some View {
    Button {
      onSelectPosition(sitting.resumePosition)
    } label: {
      HStack(alignment: .center, spacing: WhirrSpacing.small) {
        sittingDetails(sitting)
        playGlyph
      }
      .padding(.vertical, WhirrSpacing.small)
      .frame(maxWidth: .infinity, minHeight: WhirrMetric.minimumTouchTarget, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("\(ScreenAccessibilityID.itemDetailHistoryRowPrefix)\(sitting.id)")
    .accessibilityLabel(sitting.accessibilityLabel)
    .accessibilityHint("Resumes playback from where this session started.")
  }

  /// The chapters lead, since what was heard is what the list is for; without them the time
  /// listened takes the headline and is not repeated beneath.
  private func sittingDetails(_ sitting: ItemDetailHistorySitting) -> some View {
    VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
      sittingHeadline(sitting)
      if sitting.spans.isEmpty == false {
        ItemDetailHistorySpanBar(spans: sitting.spans, tint: accent)
          .padding(.vertical, WhirrSpacing.xxSmall)
      }
      if sitting.placeLabel != nil {
        Text(sitting.summaryLabel)
          .font(WhirrTypeToken.caption.font)
          .foregroundStyle(WhirrColorToken.textSecondary.color)
      }
    }
  }

  @ViewBuilder
  private func sittingHeadline(_ sitting: ItemDetailHistorySitting) -> some View {
    if Self.stacksClock(at: dynamicTypeSize) {
      VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
        placeText(sitting)
        clockText(sitting)
      }
    } else {
      HStack(alignment: .firstTextBaseline) {
        placeText(sitting)
          .lineLimit(2)
        Spacer(minLength: WhirrSpacing.xSmall)
        clockText(sitting)
      }
    }
  }

  private func placeText(_ sitting: ItemDetailHistorySitting) -> some View {
    Text(sitting.placeLabel ?? sitting.summaryLabel)
      .font(WhirrTypeToken.body.font.weight(.semibold))
  }

  private func clockText(_ sitting: ItemDetailHistorySitting) -> some View {
    Text(sitting.clockLabel)
      .font(WhirrTypeToken.subheadline.font.monospacedDigit())
      .foregroundStyle(WhirrColorToken.textSecondary.color)
  }

  /// Shows that a row plays; the row itself is the one button.
  private var playGlyph: some View {
    Image(systemName: "play.fill")
      .font(WhirrTypeToken.caption.font.weight(.bold))
      .foregroundStyle(accent)
      // The circle is fixed, so the glyph stops growing before it spills out.
      .dynamicTypeSize(...DynamicTypeSize.xLarge)
      .frame(width: 32, height: 32)
      .background(Circle().fill(accent.opacity(0.14)))
      .accessibilityHidden(true)
  }
}
