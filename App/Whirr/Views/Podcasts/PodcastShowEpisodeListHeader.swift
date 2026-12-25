import AppModel
import DesignSystem
import SwiftUI

/// The control row above a show's episodes: the status chips, and under them the archived line
/// when the current chip and season hide any archives. The season choice lives in the show's
/// options menu, where a show's many seasons fit; beside the chips it squeezed them.
struct PodcastShowEpisodeListHeader: View {
  let filter: PodcastEpisodeFilter
  let accent: Color?
  let onSelectFilter: (PodcastEpisodeFilter) -> Void
  /// Archived episodes the chip and season match; zero hides the line.
  var archivedCount = 0
  var isShowingArchived = false
  var onToggleArchived: () -> Void = {}

  var body: some View {
    VStack(alignment: .leading, spacing: WhirrSpacing.xSmall) {
      chips
      if archivedCount > 0 {
        archivedLine
      }
    }
  }

  private var chips: some View {
    let filters = PodcastEpisodeFilter.allCases
    return MediaFilterPicker(
      title: "Episode Filter",
      labels: filters.map(PodcastShowListCopy.filterLabel),
      selectedIndex: filters.firstIndex(of: filter) ?? 0,
      style: .chips,
      selectionTint: accent,
      onSelect: { index in
        guard filters.indices.contains(index) else { return }
        onSelectFilter(filters[index])
      }
    )
    .accessibilityIdentifier(PodcastAccessibilityID.showFilter)
  }

  /// A mode rather than a fifth chip: archives join whichever chip is chosen, so the line states
  /// the count and is itself the switch.
  private var archivedLine: some View {
    HStack(spacing: WhirrSpacing.small) {
      Label(PodcastShowListCopy.archivedCount(archivedCount), systemImage: PodcastEpisodeRowView.archivedSystemImage)
        .labelStyle(.titleAndIcon)
        .foregroundStyle(.secondary)
      Spacer(minLength: WhirrSpacing.small)
      Button(PodcastShowListCopy.archivedToggle(isShowing: isShowingArchived), action: onToggleArchived)
        .buttonStyle(.borderless)
        .fontWeight(.semibold)
        .tint(accent ?? AppChrome.brandTint)
        .frame(minHeight: WhirrMetric.minimumTouchTarget)
    }
    .font(WhirrTypeToken.caption.font)
    .padding(.horizontal, WhirrSpacing.medium)
  }
}
