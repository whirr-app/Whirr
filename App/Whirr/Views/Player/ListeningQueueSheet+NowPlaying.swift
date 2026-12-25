import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI

/// What sits above the queue (UN.3): the tab's total, the Now Playing card in the sheet and the
/// tab, and the "Then:" hand-off line in every style. Inline skips the card, since the player's own
/// header already shows it.
extension ListeningQueueSheet {
  var nowPlayingCard: ListeningQueueSheetPresentation.NowPlayingCard? {
    ListeningQueueSheetPresentation.nowPlayingCard(
      nowPlaying: playback.nowPlayingIdentity, displayed: playback.displayedItem)
  }

  var showsNowPlayingCard: Bool { style != .inline && nowPlayingCard != nil }

  var handOffLine: ListeningQueueSheetPresentation.HandOffLine? {
    ListeningQueueSheetPresentation.handOffLine(for: chapterHandOff)
  }

  /// The leading section, or nothing. Its rows are not queue rows: no move, swipe or removal.
  @ViewBuilder func leadingSection() -> some View {
    if hasLeadingSection {
      Section {
        if showsHeaderRow, let headerSummary {
          headerRow(headerSummary)
        }
        if showsNowPlayingCard, let card = nowPlayingCard {
          nowPlayingRow(card)
        }
        if let handOffLine {
          ListeningQueueHandOffLine(line: handOffLine, playback: playback)
            .listRowBackground(rowBackground)
            .listRowSeparator(.hidden)
        }
      }
    }
  }

  /// "2 items · 6 hr 26 min" under the tab's large title.
  private func headerRow(_ summary: ListeningQueueSheetPresentation.HeaderSummary) -> some View {
    Text(summary.text)
      .font(WhirrTypeToken.subheadline.font.monospacedDigit())
      .foregroundStyle(WhirrMetadataProminence.queueRowSubtitle.adaptiveStyle)
      .accessibilityLabel(summary.accessibilityLabel)
      .listRowBackground(rowBackground)
      .listRowSeparator(.hidden)
      .moveDisabled(true)
  }

  private func nowPlayingRow(_ card: ListeningQueueSheetPresentation.NowPlayingCard) -> some View {
    let source = followedShowArtworkSources?.source(for: card.itemID)
    return Button {
      if let onOpenNowPlaying { onOpenNowPlaying() } else { onDismiss() }
    } label: {
      ListeningQueueNowPlayingCardContent(
        card: card, playback: playback,
        cover: CoverImageView(
          itemID: card.itemID, title: card.title,
          displaySize: ListeningQueueSheetPresentation.leadCoverSize, client: coverClient,
          source: source, author: card.subtitle, role: .libraryThumbnail, revision: .unversioned))
    }
    .buttonStyle(.plain)
    .accessibilityHint(ListeningQueueSheetPresentation.nowPlayingHint)
    .editorialCardListRow(anchorWash ?? .neutral, horizontalInset: WhirrSpacing.small)
    .listRowSeparator(.hidden)
    .moveDisabled(true)
  }
}

/// The card's copy. Its time left is a leaf of its own, so the playhead never redraws the queue.
private struct ListeningQueueNowPlayingCardContent<Cover: View>: View {
  let card: ListeningQueueSheetPresentation.NowPlayingCard
  let playback: PlaybackModel
  let cover: Cover

  private static var coverSize: CGFloat { ListeningQueueSheetPresentation.leadCoverSize }

  var body: some View {
    HStack(alignment: .center, spacing: WhirrSpacing.small) {
      cover
        .frame(width: Self.coverSize, height: Self.coverSize)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
        Text(ListeningQueueSheetPresentation.nowPlayingHeader)
          .font(WhirrTypeToken.caption.font.weight(.semibold))
          .foregroundStyle(WhirrMetadataProminence.queueRowLabel.adaptiveStyle)
        Text(card.title)
          .font(WhirrTypeToken.headline.font)
          .lineLimit(2)
        if card.subtitle.isEmpty == false {
          Text(card.subtitle)
            .font(WhirrTypeToken.caption.font)
            .foregroundStyle(WhirrMetadataProminence.queueRowSubtitle.adaptiveStyle)
            .lineLimit(1)
        }
        NowPlayingTimeLeft(card: card, playback: playback)
      }
      Spacer(minLength: 0)
    }
    .frame(minHeight: WhirrMetric.minimumTouchTarget)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
  }
}

/// Reads the playhead at the list rate, so only this caption redraws, about once a minute.
private struct NowPlayingTimeLeft: View {
  let card: ListeningQueueSheetPresentation.NowPlayingCard
  let playback: PlaybackModel

  var body: some View {
    let position = playback.listPositionSeconds(
      itemID: card.itemID, episodeID: card.episodeID, persisted: 0)
    if let text = ListeningQueueSheetPresentation.nowPlayingTimeText(
      durationSeconds: card.durationSeconds, positionSeconds: position)
    {
      Text(text)
        .font(WhirrTypeToken.caption.font.monospacedDigit())
        .foregroundStyle(WhirrMetadataProminence.queueRowSubtitle.adaptiveStyle)
    }
  }
}

/// "Then: When the Book Ends ▾", a two-option menu, or the read-only line when the hand-off is
/// fixed. It is the
/// choice's only control: the toolbar ⋯ no longer mirrors it.
private struct ListeningQueueHandOffLine: View {
  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif
  let line: ListeningQueueSheetPresentation.HandOffLine
  let playback: PlaybackModel

  var body: some View {
    #if DEBUG
      let _ = renderProbe?.count("ListeningQueueHandOffLine")
    #endif
    switch line {
    case .fixed:
      label(showsChevron: false)
    case .choice:
      Menu {
        Picker(selection: choice) {
          Text(ListeningQueueSheetPresentation.handOffBookEndsLabel).tag(false)
          Text(ListeningQueueSheetPresentation.chapterHandOffNextLabel).tag(true)
        } label: {
          EmptyView()
        }
        .pickerStyle(.inline)
      } label: {
        label(showsChevron: true)
      }
      .accessibilityHint(ListeningQueueSheetPresentation.handOffMenuHint)
    }
  }

  private var choice: Binding<Bool> {
    Binding(
      get: { playback.upNextAfterChapter },
      set: { playback.setUpNextAfterChapter($0) })
  }

  private func label(showsChevron: Bool) -> some View {
    HStack(spacing: WhirrSpacing.xxSmall) {
      Image(systemName: ListeningQueueSheetPresentation.chapterHandOffSymbol)
        .accessibilityHidden(true)
      Text(ListeningQueueSheetPresentation.handOffLineText(line))
      if showsChevron {
        Image(systemName: "chevron.up.chevron.down")
          .imageScale(.small)
          .accessibilityHidden(true)
      }
    }
    .font(WhirrTypeToken.caption.font.weight(.medium))
    .foregroundStyle(WhirrMetadataProminence.queueRowSubtitle.adaptiveStyle)
    .frame(minHeight: WhirrMetric.minimumTouchTarget, alignment: .leading)
  }
}
