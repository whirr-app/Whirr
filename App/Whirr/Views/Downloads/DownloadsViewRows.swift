import AppModel
import DesignSystem
import Persistence
import SwiftUI

/// One open show's episode rows, each its own `List` row beneath the show's header. Its show model belongs to the screen rather than to this subtree
/// (see `DownloadsViewPresentation.episodeObservationWarmUp` for why the observation must be open
/// before the folder is built). Every episode removal is handed up to the screen to confirm,
/// because this subtree's rows are the ones a swipe tears down.
struct DownloadedPodcastEpisodesView: View {
  let itemID: String
  let model: PodcastShowModel
  let onRequestDelete: (PendingDownloadDeletion) -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let content = DownloadsViewPresentation.episodeFolderContent(
      state: model.state, hasEpisodes: model.filteredEpisodes.isEmpty == false)
    Group {
      switch content {
      case .episodes:
        ForEach(model.filteredEpisodes) { episode in
          episodeRow(episode)
        }
        .transition(.opacity)
      case .loading:
        // A redacted copy of the empty line, so loading, empty and unavailable are one row height
        // and the folder never jumps as the first answer lands.
        Text(Self.emptyFolderText)
          .font(WhirrTypeToken.caption.font)
          .redacted(reason: .placeholder)
          .downloadedEpisodeListRow()
          .accessibilityLabel("Loading…")
          .selectionDisabled()
          .transition(.opacity)
      case .empty:
        Text(Self.emptyFolderText)
          .font(WhirrTypeToken.caption.font)
          .foregroundStyle(WashInk.secondary)
          .downloadedEpisodeListRow()
          .selectionDisabled()
      case .unavailable(let state):
        Text(state.copyText)
          .font(WhirrTypeToken.caption.font)
          .foregroundStyle(WashInk.secondary)
          .downloadedEpisodeListRow()
          .selectionDisabled()
      }

      if let error = model.actionErrorMessage {
        Text(error)
          .font(WhirrTypeToken.caption2.font)
          .foregroundStyle(WashInk.destructive)
          .downloadedEpisodeListRow()
          .selectionDisabled()
      }
    }
    .animation(StateMotion.crossfade(reduceMotion: reduceMotion), value: content)
  }

  private static let emptyFolderText: LocalizedStringResource = "No downloaded episodes"

  @ViewBuilder private func episodeRow(_ episode: PodcastEpisodeSummary) -> some View {
    // Its own view over the episode value: the folder re-runs on any episode's download edge in
    // the show, and only a row whose episode changed needs to redraw.
    let label = DownloadedEpisodeLabel(
      title: DownloadsViewPresentation.episodeTitle(episode),
      detail: DownloadsViewPresentation.episodeDetail(episode),
      spokenDetail: DownloadsViewPresentation.spokenEpisodeDetail(episode),
      sizeText: DownloadsViewPresentation.episodeSize(bytes: episode.sizeBytes.map(Int64.init))
    )
    .equatable()
    .downloadedEpisodeListRow()
    // Only reached through an open show, whose episodes selection does not draw (the show is
    // selected whole). Removing one episode is this swipe.
    label
      .downloadDeleteSwipeAction(
        label: "Remove \(episode.title)",
        hint: "Asks for confirmation before removing this downloaded episode."
      ) {
        onRequestDelete(
          PendingDownloadDeletion(
            id: episode.id,
            alertTitle: DownloadsViewPresentation.episodeDeleteTitle(title: episode.title),
            message: DownloadsViewPresentation.episodeDeleteMessage
          ) {
            await model.removeDownload(episode.id)
          })
      }
      .accessibilityIdentifier(
        ScreenAccessibilityID.storageEpisodeRowPrefix + itemID + "." + episode.id)
  }

}

/// One downloaded episode under its show, the same for a server show and a device feed: the
/// title, a date · length line, and the size on the trailing edge.
struct DownloadedEpisodeLabel: View, Equatable {
  let title: String
  let detail: String
  /// `detail` as VoiceOver reads it, the length in words.
  let spokenDetail: String
  let sizeText: String?
  var isDetail = false

  var body: some View {
    HStack {
      VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
        Text(title)
          .font(isDetail ? .headline : WhirrTypeToken.subheadline.font.weight(.semibold))
          .lineLimit(2)
        if detail.isEmpty == false {
          Text(detail)
            .font(isDetail ? .subheadline : WhirrTypeToken.caption2.font)
            .foregroundStyle(WashInk.secondary)
            .lineLimit(1)
        }
      }
      Spacer(minLength: WhirrSpacing.small)
      if let sizeText {
        Text(sizeText)
          .font(isDetail ? .subheadline : WhirrTypeToken.caption.font)
          .monospacedDigit()
          .foregroundStyle(WashInk.secondary)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      [title, spokenDetail.isEmpty ? nil : spokenDetail, sizeText].compactMap { $0 }
        .joined(separator: ", "))
  }
}

/// A show header's trailing glyph (`DownloadsViewPresentation.expansionChevronSymbol`). The
/// header's hint says what a tap does, so the glyph is not read.
struct DownloadsExpansionChevron: View {
  let isExpanded: Bool

  var body: some View {
    Image(systemName: DownloadsViewPresentation.expansionChevronSymbol(isExpanded: isExpanded))
      .font(WhirrTypeToken.caption.font.weight(.semibold))
      .foregroundStyle(WashInk.secondary)
      .contentTransition(.symbolEffect(.replace))
      .accessibilityHidden(true)
  }
}

extension View {
  /// A show's episode as a `List` row of its own, set in to the header's copy column
  /// (`DownloadsViewPresentation.episodeRowLeadingInset`), with a hairline under it from that
  /// column, as the plain rows around it draw theirs.
  func downloadedEpisodeListRow() -> some View {
    downloadedEpisodeRowBody().downloadedEpisodeListRowTraits()
  }

  /// The episode row's own drawing: its padding, tap shape and hairline.
  func downloadedEpisodeRowBody() -> some View {
    frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, ArtworkLedRowMetrics.plainVerticalPadding)
      .contentShape(Rectangle())
      .plainRowSeparator(isShown: true, leadingInset: 0)
  }

  /// The episode row's `List` traits. They must be applied outside any `.equatable()` wrapping
  /// the row: `List` does not read row traits from inside an `EquatableView`, and the row falls
  /// back to the system inset, separator and fill.
  func downloadedEpisodeListRowTraits(leading: CGFloat = DownloadsViewPresentation.episodeRowLeadingInset) -> some View
  {
    listRowInsets(
      EdgeInsets(
        top: 0, leading: leading, bottom: 0,
        trailing: WhirrSpacing.medium)
    )
    .listRowSeparator(.hidden)
    .listRowBackground(Color.clear)
  }

  /// The header row of a show that opens into its episodes: the row, then the chevron, with the
  /// row's hairline drawn under both.
  func downloadsShowHeader(isExpanded: Bool) -> some View {
    HStack(spacing: WhirrSpacing.small) {
      self
      DownloadsExpansionChevron(isExpanded: isExpanded)
    }
    .contentShape(Rectangle())
    .plainRowSeparator(isShown: true)
  }

  func downloadPurgeConfirmationAlert(
    isPresented: Binding<Bool>,
    title: String,
    message: String,
    onConfirm: @escaping () -> Void,
    onCancel: @escaping () -> Void
  ) -> some View {
    alert(title, isPresented: isPresented) {
      Button(StorageCopy.confirmRemove, role: .destructive, action: onConfirm)
        .accessibilityHint(message)
      Button(StorageCopy.cancel, role: .cancel, action: onCancel)
    } message: {
      Text(message)
    }
  }

  /// The one delete swipe for every download row: a red capsule, trash glyph over "Remove". Red is
  /// stated because the inherited near-white scene tint would give a white capsule under a white
  /// glyph; no role, as `.destructive` collapses the row before the confirmation is answered
  /// (`DownloadsViewPresentation.SwipeDeleteButtonRole`). `label` is what VoiceOver reads.
  ///
  /// `carriesMenuTwin` is false where the shared item menu closes with the same removal
  /// (`ItemMenuClosingAction`), so two menus don't compete for the press.
  @ViewBuilder
  func downloadDeleteSwipeAction(
    label: String,
    hint: String,
    isDeleting: Bool = false,
    carriesMenuTwin: Bool = true,
    action: @escaping () -> Void
  ) -> some View {
    let title = DownloadsViewPresentation.deleteActionTitle
    let systemImage = DownloadsViewPresentation.deleteActionSystemImage

    let swiped = swipeActions(
      edge: .trailing,
      allowsFullSwipe: DownloadsViewPresentation.allowsFullSwipeToDelete
    ) {
      Button(action: action) {
        Label(title, systemImage: systemImage)
      }
      .disabled(isDeleting)
      .tint(.red)
      .accessibilityLabel(label)
      .accessibilityHint(hint)
    }
    if carriesMenuTwin {
      swiped.contextMenu {
        Button(role: .destructive, action: action) {
          Label(title, systemImage: systemImage)
        }
        .disabled(isDeleting)
      }
    } else {
      swiped
    }
  }
}
