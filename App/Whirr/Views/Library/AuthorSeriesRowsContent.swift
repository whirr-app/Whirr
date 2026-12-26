import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI

/// The row layout of the author and series destinations: plain rows on the page, no cards. An
/// author lists each series as one row that opens it, then its loose books; a series lists its
/// books in reading order, numbered. Lives inside the screen's lazy stack, so it draws its own
/// hairlines rather than a list's.
struct AuthorSeriesRowsContent: View {
  let columns: Int
  let regular: Bool
  let layout: AuthorSeriesRowsLayout
  let target: AuthorSeriesModel.Target
  let hasMore: Bool
  let coverClient: any ArtworkServing
  let playbackProgress: (String) -> ItemPlaybackProgress?
  let finishedStatus: FinishedStatusStore
  let playback: PlaybackModel
  let actions: ItemActionsModel
  let onSelectItem: (ItemSummary) -> Void
  let onPresentReader: (String, String, ItemMediaCategory) -> Void
  let onSearch: (String) -> Void
  let onOpenSeries: (NavigationModel.Route) -> Void

  var body: some View {
    switch layout {
    case .author(let series, let books):
      if layout.showsHeadings {
        heading(AuthorSeriesRowsPresentation.seriesHeading)
      }
      directory {
        ForEach(Array(series.enumerated()), id: \.element.id) { index, section in
          AuthorSeriesSeriesRow(
            regular: regular, section: section, hasMore: hasMore, showsSeparator: index + columns < series.count,
            coverClient: coverClient, onOpen: onOpenSeries)
        }
      }
      if layout.showsHeadings {
        heading(AuthorSeriesCopy.standaloneHeading)
      }
      directory { bookRows(books, showsSequenceGutter: false) }
    case .series(let books):
      bookRows(
        books,
        showsSequenceGutter: AuthorSeriesRowsPresentation.showsSequenceGutter(for: books))
    }
  }

  @ViewBuilder
  private func directory<Rows: View>(@ViewBuilder rows: () -> Rows) -> some View {
    if columns == 2 {
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: WhirrSpacing.large), count: 2), spacing: 0) {
        rows()
      }
    } else {
      rows()
    }
  }

  private func bookRows(
    _ books: [AuthorSeriesBookEntry], showsSequenceGutter: Bool
  ) -> some View {
    ForEach(Array(books.enumerated()), id: \.element.id) { index, entry in
      AuthorSeriesBookRow(
        regular: regular, entry: entry,
        target: target,
        showsSequenceGutter: showsSequenceGutter,
        showsSeparator: index + columns < books.count,
        coverClient: coverClient,
        playbackProgress: playbackProgress(entry.row.entityID),
        finishedStatus: finishedStatus,
        playback: playback,
        actions: actions,
        onSelectItem: onSelectItem,
        onPresentReader: onPresentReader,
        onSearch: onSearch)
    }
  }

  private func heading(_ text: String) -> some View {
    Text(text)
      .font(WhirrTypeToken.title.font)
      .foregroundStyle(WhirrColorToken.textPrimary.color)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.top, WhirrSpacing.small)
      .accessibilityAddTraits(.isHeader)
  }
}

/// One series on an author's page: its covers fanned, its name, its count and kinds. Opens the
/// series's own page, where its books are read in order.
struct AuthorSeriesSeriesRow: View {
  let regular: Bool
  private var scale: CGFloat { regular ? 1.6 : 1 }
  let section: AuthorSeriesSection
  let hasMore: Bool
  let showsSeparator: Bool
  let coverClient: any ArtworkServing
  let onOpen: (NavigationModel.Route) -> Void

  var body: some View {
    Button {
      onOpen(AuthorSeriesRowsPresentation.seriesRoute(for: section))
    } label: {
      HStack(alignment: .center, spacing: WhirrSpacing.small) {
        LibraryEntityCoverStack(
          covers: AuthorSeriesRowsPresentation.coverItems(in: section),
          placeholderKind: .series, coverClient: coverClient
        )
        .scaleEffect(scale)
        .frame(
          width: LibraryEntityCoverStackMetrics.stackWidth * scale,
          height: LibraryEntityCoverStackMetrics.stackHeight * scale)

        VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
          Text(section.displayName)
            .font(WhirrTypeToken.headline.font)
            .foregroundStyle(WhirrColorToken.textPrimary.color)
            .fixedSize(horizontal: false, vertical: true)
          HStack(alignment: .center, spacing: WhirrSpacing.xSmall) {
            if let detail = AuthorSeriesRowsPresentation.seriesDetail(
              for: section, hasMore: hasMore)
            {
              Text(detail)
                .font(WhirrTypeToken.caption.font)
                .foregroundStyle(WashInk.secondary)
            }
            LibraryEntityKindGlyphs(
              categories: AuthorSeriesRowsPresentation.categories(in: section))
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        Image(systemName: "chevron.right")
          .font(WhirrTypeToken.caption.font.weight(.semibold))
          .foregroundStyle(WhirrMetadataProminence.tertiary.adaptiveStyle)
          .accessibilityHidden(true)
      }
      .frame(maxWidth: .infinity, minHeight: WhirrMetric.minimumTouchTarget, alignment: .leading)
      .padding(.vertical, ItemListRowMetrics.listVerticalInset)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      AuthorSeriesRowsPresentation.seriesAccessibilityLabel(for: section, hasMore: hasMore)
    )
    .accessibilityAddTraits(.isButton)
    .plainRowSeparator(
      isShown: showsSeparator,
      leadingInset: LibraryEntityCoverStackMetrics.stackWidth * scale + WhirrSpacing.small)
  }
}

/// One book, drawn like a Library title row. On a series page a column of reading-order numbers
/// leads the row, and the line under the title leaves the number to it.
struct AuthorSeriesBookRow: View {
  let regular: Bool
  private var metrics: ItemListRowMetrics {
    guard regular else { return .thumbnail }
    return ItemListRowMetrics(
      coverSize: target.isSeriesDestination ? 140 : 88,
      verticalPadding: WhirrSpacing.small, titleLineLimit: nil, authorLineLimit: nil)
  }
  let entry: AuthorSeriesBookEntry
  let target: AuthorSeriesModel.Target
  let showsSequenceGutter: Bool
  let showsSeparator: Bool
  let coverClient: any ArtworkServing
  let playbackProgress: ItemPlaybackProgress?
  let finishedStatus: FinishedStatusStore
  let playback: PlaybackModel
  let actions: ItemActionsModel
  let onSelectItem: (ItemSummary) -> Void
  let onPresentReader: (String, String, ItemMediaCategory) -> Void
  let onSearch: (String) -> Void

  @Environment(\.bookZoomTransitionContext) private var bookZoomTransition
  @Environment(\.bookZoomTransitionOccurrencePrefix) private var bookZoomOccurrencePrefix
  @ScaledMetric(relativeTo: .subheadline) private var gutterWidth: CGFloat = 24

  private var row: SearchResultRow { entry.row }

  var body: some View {
    let summary = AuthorSeriesRowPresentation.itemSummary(for: row)
    let occurrence =
      "\(bookZoomOccurrencePrefix)/author-series/\(entry.section.id)/\(row.entityID)"
    // The playhead is read inside the reader, below the context menu, so a tick moves the playing
    // book's bar without rebuilding an open menu; see `DisplayedPositionReader`. Reading progress
    // has no playhead, so only an audiobook asks.
    DisplayedPositionReader(
      playback: playback, itemID: row.entityID, episodeID: nil,
      persisted: row.mediaCategory == .audiobook ? playbackProgress?.currentTime : nil
    ) { positionSeconds in
      rowButton(summary: summary, occurrence: occurrence, positionSeconds: positionSeconds)
    }
    .modifier(
      SearchItemContextMenuModifier(
        row: row,
        menu: SearchViewPresentation.contextMenu(for: row),
        coverClient: coverClient,
        finishedStatus: finishedStatus,
        playback: playback,
        actions: actions,
        onSelectItem: { selectItem(summary, occurrence: occurrence) },
        onPresentReader: onPresentReader,
        onSearch: onSearch)
    )
    .plainRowSeparator(isShown: showsSeparator, leadingInset: separatorInset)
  }

  private var separatorInset: CGFloat {
    let coverColumn = metrics.coverSize + WhirrSpacing.small
    return showsSequenceGutter ? gutterWidth + WhirrSpacing.small + coverColumn : coverColumn
  }

  /// The stored progress at the displayed position, when `DisplayedPositionReader` resolved one.
  private func displayedProgress(positionSeconds: Double?) -> ItemPlaybackProgress? {
    guard let playbackProgress, let positionSeconds else { return playbackProgress }
    return ItemPlaybackProgress(
      currentTime: positionSeconds,
      ebookProgress: playbackProgress.ebookProgress, isFinished: playbackProgress.isFinished)
  }

  private func rowButton(
    summary: ItemSummary, occurrence: String, positionSeconds: Double?
  ) -> some View {
    let playbackStatus = finishedStatus.playbackStatus(row.entityID)
    let progressFraction = AuthorSeriesRowPresentation.progressFraction(
      for: row, progress: displayedProgress(positionSeconds: positionSeconds),
      status: playbackStatus)
    // The bar is the richer in-progress treatment, so the badge only speaks when the bar is
    // silent, or when the state is finished, which no bar can say.
    let rowStatus = LibraryBrowsePresentation.rowPlaybackStatus(playbackStatus: playbackStatus)
    let status = (rowStatus == .finished || progressFraction == nil) ? rowStatus : nil

    return Button {
      selectItem(summary, occurrence: occurrence)
    } label: {
      HStack(spacing: WhirrSpacing.small) {
        if showsSequenceGutter {
          Text(AuthorSeriesRowsPresentation.sequenceGutter(for: row) ?? "")
            .font(WhirrTypeToken.subheadline.font.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(WashInk.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(width: gutterWidth, alignment: .trailing)
        }
        ItemListRow(
          title: row.title,
          author: AuthorSeriesRowsPresentation.bookDetail(
            for: row, showsSequenceGutter: showsSequenceGutter),
          metrics: metrics
        ) {
          cover(summary: summary, occurrence: occurrence)
        } progress: {
          // On the caption line, in the badge's place: the only room every row has, whether its
          // title fits one line, steps down to two, or grows. The slot adds no height.
          if let status {
            LibraryPlaybackStatusBadge(itemID: row.entityID, status: status)
          } else if let progressFraction {
            PlaybackProgressBar(fraction: progressFraction)
              .frame(width: AuthorSeriesRowsPresentation.progressBarWidth)
              .accessibilityHidden(true)
          }
        }
      }
      .padding(.vertical, ItemListRowMetrics.listVerticalInset)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(
      AuthorSeriesRowPresentation.accessibilityLabel(
        for: row, in: entry.section, target: target, playbackStatus: playbackStatus,
        progressFraction: progressFraction)
    )
  }

  /// Match the artwork variant handed to detail while preserving each cover's aspect ratio.
  private func cover(summary: ItemSummary, occurrence: String) -> some View {
    CoverImageView(
      itemID: row.entityID, title: row.title,
      displaySize: regular ? AuthorSeriesView.artworkDisplaySize : AuthorSeriesRowsPresentation.artworkDisplaySize,
      client: coverClient,
      source: nil, author: row.subtitle,
      role: regular ? .homeCard : AuthorSeriesRowsPresentation.artworkRole,
      presentation: .fitTransparent,
      artworkMarks: CoverArtworkMarks(
        mediaKind: AuthorSeriesRowPresentation.mediaBadge(for: row)?.kind),
      revision: row.artworkRevision
    )
    .bookZoomTransitionSource(bookZoomTransition?.source(item: summary, occurrence: occurrence))
  }

  private func selectItem(_ summary: ItemSummary, occurrence: String) {
    if let bookZoomTransition,
      bookZoomTransition.selectBook(
        summary, occurrence: occurrence, artworkRole: AuthorSeriesRowsPresentation.artworkRole,
        displaySize: AuthorSeriesRowsPresentation.artworkDisplaySize)
    {
    } else {
      onSelectItem(summary)
    }
  }
}
