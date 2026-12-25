import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI
import SyncEngine

/// The sectioned results list for a settled, non-empty `SearchModel.State.results`. Section,
/// match-reason, glyph and routing logic lives in `SearchViewPresentation`; this view only lays
/// rows out and wires taps through to the callers `SearchView` exposes.
struct SearchResultsList: View {
  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif
  let sections: [SearchSection]
  let banner: String?
  let coverClient: any ArtworkServing
  /// Read synchronously per row, never a per-row observation.
  let downloadStatus: DownloadStatusStore
  let finishedStatus: FinishedStatusStore
  let actions: ItemActionsModel
  let playback: PlaybackModel
  /// `parentItemID -> show title`, resolved by `SearchView` via `LibraryReading`. A plain value
  /// so `SearchViewPresentation.episodeShowName` stays a pure, testable function.
  let showTitles: [String: String]
  /// Sections with a `loadMore(section:)` call in flight. Owned by `SearchView`, since
  /// `SearchModel.loadMore` exposes no loading flag.
  let loadingSections: Set<SearchResultKind>
  let onSelectItem: (ItemSummary, BookZoomTransitionSource?) -> Void
  let onSelectRoute: (NavigationModel.Route) -> Void
  /// An episode result opens the episode card; `selectItem(_:)` falls back to `onSelectItem`'s
  /// show push only when a ref can't be built from the row
  /// (`SearchViewPresentation.episodeRef(for:)`).
  let onSelectEpisode: (String, String) -> Void
  /// Opens the reader for an ebook row's long-press Read entry. Threaded from `LibraryShellView`
  /// like `onSelect`.
  let onPresentReader: (String, String, ItemMediaCategory) -> Void
  let onSearch: (String) -> Void
  /// Pages the next batch for one section. `SearchView` wraps it with its `loadingSections`
  /// bookkeeping.
  let onLoadMore: (SearchResultKind) async -> Void
  /// Followed direct feeds' sections, drawn after the server's. `nil` draws none.
  var directFeeds: SearchDirectFeedsContent? = nil
  /// The Include Podcast Directory checkbox and Apple's rows. `nil` draws neither, and the list is
  /// exactly the library's.
  var directory: SearchDirectoryContent? = nil
  /// The library half's status when it has no rows or is waiting on new ones. Set only with
  /// `directory`, which keeps this list on screen through those states.
  var libraryStatus: SearchLibraryStatusContent? = nil
  /// Library rows held from the previous query, dimmed and inert until the new set lands. Only the
  /// library's rows: the checkbox and the directory stay live.
  var isHeld = false

  /// The padding above and below a result, applied inside the row's button so it is part of the
  /// tap target rather than a dead band between rows. Results are plain rows, not cards: a card per
  /// author or series spent a card's height on a name and a placeholder glyph.
  static var rowVerticalPadding: CGFloat { ArtworkLedRowMetrics.plainVerticalPadding }

  /// Where an item result's hairline starts: under its text, past its larger search cover.
  static var itemSeparatorLeadingInset: CGFloat {
    SearchViewPresentation.cardCoverSize + WhirrSpacing.small
  }

  @Environment(\.displayScale) private var displayScale
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.bookZoomTransitionContext) private var bookZoomTransition
  @Environment(\.offlineAvailability) private var offlineAvailability
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @State private var artworkPrefetcher = DirectionalArtworkPrefetcher()
  @State private var availableWidth: CGFloat = 0

  var pageInset: CGFloat {
    SearchViewPresentation.pageInset(
      availableWidth: availableWidth, horizontalSizeClass: horizontalSizeClass)
  }

  var body: some View {
    #if DEBUG
      let _ = renderProbe?.count("SearchResultsList")
    #endif
    // Computed once per render, not rebuilt inside a row's `onAppear`. Flattened across every
    // section so the prefetcher's ahead/behind window stays correct past the first section.
    let orderedSections = SearchViewPresentation.orderedSections(sections)
    let coverIDs = SearchViewPresentation.flattenedCoverItemIDs(orderedSections)
    let coverIndexByRowID = SearchViewPresentation.coverIndexByRowID(orderedSections)
    let coverRevisionsByID = SearchViewPresentation.coverRevisionsByID(orderedSections)
    let nowPlaying = playback.nowPlayingIdentity

    return VStack(spacing: 0) {
      if let banner, banner.isEmpty == false {
        Text(banner)
          .font(WhirrTypeToken.caption.font)
          .foregroundStyle(WashInk.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .editorialCardSurface(.neutral)
          .padding(.horizontal, pageInset)
          .padding(.vertical, WhirrSpacing.xSmall)
      }
      List {
        if let directory {
          directoryToggleRow(
            directory, hasLibraryRows: orderedSections.isEmpty == false || directFeeds != nil)
        }
        if let libraryStatus {
          libraryStatusRow(libraryStatus)
        }
        librarySections(
          orderedSections, coverIDs: coverIDs, coverIndexByRowID: coverIndexByRowID,
          coverRevisionsByID: coverRevisionsByID, nowPlaying: nowPlaying
        )
        .opacity(isHeld ? SearchViewPresentation.heldResultsOpacity : 1)
        .allowsHitTesting(isHeld == false)
        .accessibilityHidden(isHeld)
        if let directory {
          directorySections(directory)
        }
      }
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      .background(WhirrColorToken.editorialBackground.color.ignoresSafeArea())
      .primaryScrollEdgeEffect()
      .scrollDismissesKeyboard(
        SearchViewPresentation.resultsScrollDismissal
      )
      .onDisappear { artworkPrefetcher.cancel() }
    }
    .onGeometryChange(for: CGFloat.self) { geometry in
      geometry.size.width
    } action: { width in
      availableWidth = width
    }
  }

  /// The server's sections, then the followed direct feeds'.
  @ViewBuilder
  private func librarySections(
    _ orderedSections: [SearchSection], coverIDs: [String], coverIndexByRowID: [String: Int],
    coverRevisionsByID: [String: ArtworkRevision], nowPlaying: ListeningIdentity?
  ) -> some View {
    Group {
      ForEach(orderedSections) { section in
        // The title is the section's first row, not its header: a plain list pins headers, and
        // a pinned title has no background to hide the cards scrolling under it.
        Section {
          sectionTitleRow(for: section.kind)
          ForEach(section.rows) { row in
            rowView(
              row, coverIDs: coverIDs, coverIndexByRowID: coverIndexByRowID,
              coverRevisionsByID: coverRevisionsByID, nowPlaying: nowPlaying,
              showsSeparator: row.id != section.rows.last?.id)
          }
          if SearchViewPresentation.showsLoadMore(for: section) {
            loadMoreRow(for: section.kind)
          }
        }
      }
      if let directFeeds {
        directFeedSections(directFeeds)
      }
    }
  }

  @ViewBuilder
  private func rowView(
    _ row: SearchResultRow, coverIDs: [String], coverIndexByRowID: [String: Int],
    coverRevisionsByID: [String: ArtworkRevision], nowPlaying: ListeningIdentity?,
    showsSeparator: Bool
  ) -> some View {
    switch row.kind {
    case .book, .podcast, .episode:
      itemRow(
        row, coverIDs: coverIDs, coverIndexByRowID: coverIndexByRowID,
        coverRevisionsByID: coverRevisionsByID, nowPlaying: nowPlaying,
        showsSeparator: showsSeparator)
    case .author, .series:
      entityRow(row, showsSeparator: showsSeparator)
    }
  }

  private func itemRow(
    _ row: SearchResultRow, coverIDs: [String], coverIndexByRowID: [String: Int],
    coverRevisionsByID: [String: ArtworkRevision], nowPlaying: ListeningIdentity?,
    showsSeparator: Bool
  ) -> some View {
    let lines = SearchViewPresentation.cardLines(for: row, showTitles: showTitles)
    let spokenText = SearchViewPresentation.displayAccessibilityLabel(
      for: row, showTitles: showTitles)
    let coverID = SearchViewPresentation.coverItemID(for: row)
    let menu = SearchViewPresentation.contextMenu(for: row)
    let isUnplayableOffline = offlineAvailability.isUnplayable(
      SearchViewPresentation.offlineTitle(for: row))
    let bookSource: BookZoomTransitionSource? =
      if row.kind == .book, let summary = SearchViewPresentation.itemSummary(for: row) {
        bookZoomTransition?.source(item: summary, occurrence: "search/\(row.id)")
      } else {
        nil
      }

    return Button {
      selectItem(row)
    } label: {
      SearchResultCard(lines: lines) {
        // Library's cover: fitted so a portrait ebook keeps its shape, with the kind as an
        // artwork mark on the cover rather than a glyph over it. The row's label speaks the kind.
        if let coverID {
          CoverImageView(
            itemID: coverID, title: lines.title, displaySize: SearchViewPresentation.cardCoverSize,
            client: coverClient, source: nil, presentation: .fitTransparent,
            artworkMarks: SearchViewPresentation.artworkMarks(for: row),
            isDimmed: isUnplayableOffline,
            revision: row.artworkRevision
          )
          .bookZoomTransitionSource(bookSource)
        }
      } accessory: {
        // Item-level rows only. Episode-scoped rows are excluded, matching
        // `DefaultSearchReading`'s downloadedOnly predicate.
        if row.kind == .episode {
          EmptyView()
        } else {
          OfflineBadgeRow(itemID: row.entityID, downloadStatus: downloadStatus, isCompact: true)
        }
      }
      // The row's padding sits inside the label so it is part of the tap shape. `.buttonStyle(.plain)`
      // hit-tests drawn content, not the frame, so the shape is set explicitly.
      .padding(.vertical, Self.rowVerticalPadding)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .modifier(
      SearchItemContextMenuModifier(
        row: row, menu: menu, coverClient: coverClient, finishedStatus: finishedStatus,
        playback: playback, actions: actions,
        onSelectItem: { self.selectItem(row) }, onPresentReader: onPresentReader,
        onSearch: onSearch)
    )
    // Same identity and playback status as the context menu.
    .itemSwipeActions(
      menu.map { menu in
        ItemSwipeSubject(
          itemID: menu.itemID, episodeID: menu.episodeID, category: menu.category,
          hasReadableEbook: menu.hasReadableEbook,
          playbackStatus: finishedStatus.playbackStatus(itemID: menu.itemID, episodeID: menu.episodeID),
          durationSeconds: nil)
      },
      isSelecting: false,
      nowPlaying: nowPlaying,
      playback: playback,
      actions: actions,
      onRead: menu.map { menu in { onPresentReader(menu.itemID, row.title, menu.category) } }
    )
    .plainRowSeparator(isShown: showsSeparator, leadingInset: Self.itemSeparatorLeadingInset)
    .plainArtworkListRow(horizontalInset: pageInset)
    // VoiceOver reads the title and match reason/author as one utterance, not two separate rows.
    .accessibilityElement(children: .combine)
    .accessibilityLabel(Text(spokenText))
    .unavailableOfflineAccessibility(isUnplayableOffline)
    .onAppear {
      guard coverID != nil, let index = coverIndexByRowID[row.id] else { return }
      artworkPrefetcher.observe(
        visibleIndex: index, orderedIDs: coverIDs, displaySize: SearchViewPresentation.cardCoverSize,
        displayScale: displayScale, client: coverClient, revisionsByID: coverRevisionsByID)
    }
  }

  private func sectionTitleRow(for kind: SearchResultKind) -> some View {
    sectionTitleRow(title: SearchCopy.sectionTitle(for: kind))
  }

  func sectionTitleRow(title: String) -> some View {
    Self.sectionTitleRow(title: title, pageInset: pageInset)
  }

  /// An author or series is Library's one-line entity row, not the item results' reserved
  /// three-line box: it has a name and one line under it, and no cover to show at the larger size.
  private func entityRow(_ row: SearchResultRow, showsSeparator: Bool) -> some View {
    let lines = SearchViewPresentation.cardLines(for: row, showTitles: showTitles)
    return Button {
      guard let route = SearchViewPresentation.route(for: row) else { return }
      onSelectRoute(route)
    } label: {
      ItemListRow(
        title: lines.title, author: lines.contributorCandidates.first, metrics: .thumbnail
      ) {
        Image(systemName: SearchViewPresentation.symbolName(for: row))
          .font(.title3)
          .frame(width: WhirrMetric.thumbnailCoverSize, height: WhirrMetric.thumbnailCoverSize)
          .badgeBackground(in: RoundedRectangle(cornerRadius: WhirrSpacing.small, style: .continuous))
      } progress: {
        EmptyView()
      }
      .padding(.vertical, ItemListRowMetrics.listVerticalInset)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .plainRowSeparator(isShown: showsSeparator)
    .plainArtworkListRow(horizontalInset: pageInset)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(
      Text(SearchViewPresentation.displayAccessibilityLabel(for: row, showTitles: showTitles)))
  }

  private func selectItem(_ row: SearchResultRow) {
    // An episode result opens the episode card when the row identifies both its show and itself.
    // Rows that can't fall back to the show push (`itemSummary(for:)`).
    if let ref = SearchViewPresentation.episodeRef(for: row) {
      onSelectEpisode(ref.itemID, ref.episodeID)
      return
    }
    guard let summary = SearchViewPresentation.itemSummary(for: row) else { return }
    onSelectItem(summary, bookZoomTransition?.source(item: summary, occurrence: "search/\(row.id)"))
  }

  /// Per-section load-more control, disabled and showing a `ProgressView` while its page request
  /// is in flight. The caller gates it on `SearchViewPresentation.showsLoadMore`.
  private func loadMoreRow(for kind: SearchResultKind) -> some View {
    loadMoreRow(
      isLoading: SearchViewPresentation.isLoadingMore(
        section: kind, loadingSections: loadingSections),
      action: { Task { await onLoadMore(kind) } })
  }

  func loadMoreRow(isLoading: Bool, action: @escaping () -> Void) -> some View {
    Button {
      action()
    } label: {
      // The title keeps its place under the spinner, so the row never changes size and the
      // swap is a fade rather than a reflow.
      Text(SearchCopy.loadMoreButtonTitle)
        .font(WhirrTypeToken.subheadline.font)
        .opacity(isLoading ? 0 : 1)
        .accessibilityHidden(isLoading)
        .overlay {
          ProgressView()
            .opacity(isLoading ? 1 : 0)
            .accessibilityHidden(isLoading == false)
            .accessibilityLabel(SearchViewPresentation.loadingMoreLabel)
        }
        .animation(StateMotion.crossfade(reduceMotion: reduceMotion), value: isLoading)
        .frame(maxWidth: .infinity, minHeight: WhirrMetric.minimumTouchTarget)
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .foregroundStyle(.secondary)
    .listRowInsets(
      EdgeInsets(
        top: WhirrSpacing.xSmall,
        leading: pageInset,
        bottom: WhirrSpacing.xSmall,
        trailing: pageInset)
    )
    .listRowSeparator(.hidden)
    .listRowBackground(Color.clear)
    .disabled(isLoading)
  }
}

/// Shared by search and author/series item rows so the `.itemContextMenu` call site, which needs
/// every field the modifier takes, doesn't force either row closure to spell them all inline.
struct SearchItemContextMenuModifier: ViewModifier {
  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif
  let row: SearchResultRow
  let menu:
    (
      itemID: String,
      episodeID: String?,
      category: ItemMediaCategory,
      hasReadableEbook: Bool
    )?
  let coverClient: any ArtworkServing
  let finishedStatus: FinishedStatusStore
  let playback: PlaybackModel
  let actions: ItemActionsModel
  let onSelectItem: () -> Void
  let onPresentReader: (String, String, ItemMediaCategory) -> Void
  let onSearch: (String) -> Void

  func body(content: Content) -> some View {
    #if DEBUG
      let _ = renderProbe?.count("SearchItemContextMenuModifier")
    #endif
    if let menu {
      content.itemContextMenu(
        ItemMenuSubject(
          itemID: menu.itemID,
          title: row.title,
          author: row.subtitle,
          duration: nil,
          category: menu.category,
          hasReadableEbook: menu.hasReadableEbook,
          episodeID: menu.episodeID,
          playbackStatus: {
            finishedStatus.playbackStatus(itemID: menu.itemID, episodeID: menu.episodeID)
          },
          showsNarratorLink: false,
          narrator: nil,
          coverClient: coverClient,
          revision: row.artworkRevision,
          playback: playback,
          actions: actions),
        placement: .searchResultRow,
        onOpen: onSelectItem,
        onRead: { onPresentReader(menu.itemID, row.title, menu.category) },
        onSearch: onSearch)
    } else {
      content
    }
  }
}
