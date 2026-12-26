import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI

/// The queue's rows: the Next card and the Later rows in one `ForEach` with one `onMove`, so
/// dragging a row to the top promotes it to the card and no move crosses a section.
extension ListeningQueueSheet {
  /// The bare queue, when nothing sits beside it. Its rows clear their own fill
  /// (`queueRowChrome`), so the hidden scroll background leaves the canvas showing.
  var queueList: some View {
    let rows = ListeningQueueViewPresentation.rows(model.items)
    return List {
      queueRows(rows)
    }
    .listStyle(.plain)
    .scrollContentBackground(.hidden)
    .contentMargins(.horizontal, style == .inline ? WhirrSpacing.xSmall : 0, for: .scrollContent)
    .accessibilityIdentifier(PlayerAccessibilityID.queueList)
  }

  func queueRows(_ rows: [ListeningQueueViewPresentation.Row]) -> some View {
    ForEach(rows) { row in
      queueRowChrome(queueRow(row, total: rows.count), row: row, total: rows.count)
    }
    .onMove { source, destination in
      move(rows: rows, from: source, to: destination)
    }
  }

  /// Inline, the playing item's canvas supplies the card colour. Sheets and tabs use the next cover.
  @ViewBuilder private func queueRowChrome(
    _ content: some View, row: ListeningQueueViewPresentation.Row, total: Int
  ) -> some View {
    if row.isNext, let inlineCanvas {
      let insets = EditorialCardListRowModifier.insets(
        horizontalInset: ListeningQueueSheetPresentation.nextCardInset, verticalInset: WhirrSpacing.xSmall)
      let shape = RoundedRectangle(cornerRadius: EditorialCardSurfaceModifier.cornerRadius, style: .continuous)
      content
        .padding(EditorialCardListRowModifier.contentPadding)
        .listRowInsets(insets)
        .listRowBackground(
          shape.fill(
            InlineUpNextPresentation.cardFill(
              background: inlineCanvas.backgroundRGB, light: inlineCanvas.mode == .light
            ).color
          )
          .overlay { if queueContrast == .increased { shape.strokeBorder(inlineCanvas.ink, lineWidth: 1) } }
          .padding(insets)
        )
        .listRowSeparator(.hidden)
    } else if row.isNext {
      content
        .editorialCardListRow(
          nextCardWash(row), horizontalInset: ListeningQueueSheetPresentation.nextCardInset
        )
        .listRowSeparator(.hidden)
    } else {
      content
        .listRowInsets(ListeningQueueSheetPresentation.laterRowInsets)
        .listRowBackground(rowBackground)
        .listRowSeparator(
          ListeningQueueSheetPresentation.showsSeparatorBelow(position: row.position, total: total)
            ? .automatic : .hidden,
          edges: .bottom)
    }
  }

  private func nextCardWash(_ row: ListeningQueueViewPresentation.Row) -> CoverWash {
    washes[row.identity.itemID] ?? .neutral
  }

  private func queueRow(
    _ row: ListeningQueueViewPresentation.Row, total: Int
  ) -> some View {
    let jumps = ListeningQueueSheetPresentation.queueJumps(position: row.position, total: total)
    let contextActions = ListeningQueueSheetPresentation.rowContextActions(
      for: row.category,
      displacedTitle: ListeningQueueSheetPresentation.displacedTitle(
        row: row.identity, nowPlaying: playback.nowPlayingIdentity,
        displayed: playback.displayedItem),
      jumps: jumps)
    // A tombstone already reads as unavailable; an ebook opens the reader.
    let isUnplayableOffline =
      row.isSelectable
      && offlineAvailability.isUnplayable(
        itemID: row.identity.itemID, episodeID: row.identity.episodeID, category: row.category)

    return ListeningQueueRowView(
      primaryTitle: row.primaryTitle,
      secondaryTitle: row.secondaryTitle,
      mediaKind: row.mediaKind,
      mediaKindLabel: row.mediaKindLabel,
      isNext: row.isNext,
      nextLabel: ListeningQueueSheetPresentation.nextLabel,
      isTombstone: row.isSelectable == false,
      unavailableLabel: ListeningQueueSheetPresentation.unavailableLabel,
      statusLabel: isUnplayableOffline ? ItemDownloadCopy.unavailableOffline : nil,
      detail: ListeningQueueRowDetail(
        timeText: ListeningQueueSheetPresentation.timeText(for: row),
        progressFraction: ListeningQueueSheetPresentation.progressFraction(for: row),
        showsActionsButton: false),
      positionText: ListeningQueueViewPresentation.positionText(
        rank: row.position + 1, total: total),
      moveEarlierLabel: ListeningQueueSheetPresentation.moveEarlierLabel,
      canMoveEarlier: row.canMoveEarlier,
      moveLaterLabel: ListeningQueueSheetPresentation.moveLaterLabel,
      canMoveLater: row.canMoveLater,
      removeLabel: ListeningQueueSheetPresentation.removeLabel,
      contextMenuAccessibilityLabel: ListeningQueueSheetPresentation.rowActionsLabel,
      contextMenuAccessibilityHint: ListeningQueueSheetPresentation.rowActionsHint,
      contextActions: contextActions,
      onSelect: { playNow(row) },
      onMoveEarlier: { move(row, to: row.position - 1) },
      onMoveLater: { move(row, to: row.position + 1) },
      onRemove: { remove(row) },
      onSelectAction: { action in perform(action, on: row, total: total) },
      cover: { rowCover(row, isDimmed: isUnplayableOffline) }
    )
    // Each swipe button is tinted explicitly: the expanded player hands its content
    // `.tint(Color.primary)`, and an untinted swipe button inherits it, which is how the trash
    // glyph once went unreadable on its own fill.
    .swipeActions(edge: .leading) {
      ForEach(jumps, id: \.self) { jump in
        Button {
          move(row, to: ListeningQueueSheetPresentation.destination(of: jump, total: total))
        } label: {
          Label(jump.label, systemImage: jump.systemImage)
        }
        .tint(jump == .top ? .indigo : .gray)
        .accessibilityHint(jump.hint)
      }
    }
    // The removal hint lives here, not on the row: a swipe action is a real `Button` and can carry
    // one, whereas the row's Move Earlier/Move Later custom actions cannot.
    // No `.destructive` role: that makes the List delete the row itself at once, ahead of the
    // store's removal, which lands later through the queue's observation. The row leaves when the
    // data does; `.tint(.red)` keeps the button's look.
    .swipeActions(edge: .trailing) {
      Button {
        remove(row)
      } label: {
        Label(
          ListeningQueueSheetPresentation.removeContextAction.label,
          systemImage: ListeningQueueSheetPresentation.removeContextAction.systemImage)
      }
      .tint(.red)
      .accessibilityHint(ListeningQueueSheetPresentation.removeContextAction.hint)
    }
    .accessibilityIdentifier(PlayerAccessibilityID.queueRow(identity: row.identity, rowID: row.id))
  }

  private func perform(
    _ action: MediaContextAction, on row: ListeningQueueViewPresentation.Row, total: Int
  ) {
    if let jump = ListeningQueueSheetPresentation.QueueJump(rawValue: action.id) {
      move(row, to: ListeningQueueSheetPresentation.destination(of: jump, total: total))
      return
    }
    switch action.id {
    case ListeningQueueSheetPresentation.removeContextAction.id: remove(row)
    case "play-now": playNow(row)
    case ListeningQueueSheetPresentation.swapActionID: playNow(row, swapping: true)
    default: onOpen(row.identity, row.category)
    }
  }

  /// The shared artwork pipeline and its concurrency cap, as every other list row uses it. The
  /// Next card's cover is larger, and is the one its wash is resolved from.
  private func rowCover(_ row: ListeningQueueViewPresentation.Row, isDimmed: Bool) -> some View {
    let size = ListeningQueueSheetPresentation.coverSize(isNext: row.isNext)
    return CoverImageView(
      itemID: row.identity.itemID,
      title: row.itemTitle,
      displaySize: size,
      client: coverClient,
      source: row.providerArtworkSource,
      author: row.itemAuthor,
      role: .libraryThumbnail,
      isDimmed: isDimmed,
      revision: row.artworkRevision
    )
    .frame(width: size, height: size)
  }
}
