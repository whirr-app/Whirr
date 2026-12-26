import ABSApi
import AppModel
import DesignSystem
import Foundation
import Observation
import Persistence
import SwiftUI

/// The source item that gives a card its colour is stateful screen data, not a value to derive
/// while SwiftUI is evaluating `body`. Keeping this map in an observable owner lets pagination and
/// inherited filters reconcile it without mutating view state during rendering.
@MainActor @Observable
final class AuthorSeriesWashSourceStore {
  private(set) var sourceItemIDs: [String: String] = [:]

  /// Returns the retained source while it is still visible. The candidate fallback keeps a newly
  /// materialized card filled before the first reconciliation task runs; it does not write state.
  func sourceItemID(for section: AuthorSeriesSection) -> String? {
    guard section.rows.isEmpty == false else { return nil }
    if let selected = sourceItemIDs[section.id],
      section.rows.contains(where: { $0.entityID == selected })
    {
      return selected
    }
    return section.candidateWashSourceItemID
  }

  /// Add new cards, re-point a card whose retained source was filtered away, and discard cards no
  /// longer in the model projection. Existing visible sources remain untouched when a later page
  /// changes the section's first row.
  func reconcile(_ sections: [AuthorSeriesSection]) {
    let sectionIDs = Set(sections.map(\.id))
    var next = sourceItemIDs.filter { sectionIDs.contains($0.key) }

    for section in sections {
      guard let candidate = section.candidateWashSourceItemID else { continue }
      if let selected = next[section.id],
        section.rows.contains(where: { $0.entityID == selected })
      {
        continue
      }
      next[section.id] = candidate
    }

    guard next != sourceItemIDs else { return }
    sourceItemIDs = next
  }
}

/// A bounded push onto one author's or series's item list, the destination an author/series search
/// hit lands on. Authors and series use rows. Narrators keep their filtered groups of cards.
struct AuthorSeriesView: View {
  /// The grid tile's request rung, reused for the detail-artwork preflight `LibraryShellView` fires
  /// on selection. Equals the 140-point `.homeCard` pair Home warms, not the tile's drawn width,
  /// so this destination fetches no second variant (washes are variant-independent).
  static let artworkDisplaySize = AuthorSeriesGridMetrics.coverDisplaySize

  @State private var deferredModel = DeferredModel<AuthorSeriesModel>()
  @State private var homeWashProvider: HomeWashProvider
  @State private var washSources: AuthorSeriesWashSourceStore
  @State private var bookZoomOccurrenceID = UUID()

  @State private var windowWidth: CGFloat = 0
  @Environment(\.displayScale) private var displayScale
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass

  let makeModel: () -> AuthorSeriesModel
  /// The series byline to show until the books load and state their own.
  let authorSeed: String?
  let coverClient: any ArtworkServing
  let paletteService: CoverPaletteService
  let finishedStatus: FinishedStatusStore
  let playback: PlaybackModel
  let actions: ItemActionsModel
  /// Opens a book, with the artwork rung and size the tapped cover drew at, which the detail's
  /// palette preparation keys by: a phone's rows draw the thumbnail rung, the grid the home card.
  let onSelectItem: (ItemSummary, CoverImageView.Role, CGFloat) -> Void
  /// Opens the reader for an ebook row's long-press Read entry. The ebook counterpart of
  /// `onSelect`'s push, threaded from `LibraryShellView` the same way.
  let onPresentReader: (String, String, ItemMediaCategory) -> Void
  let onSearch: (String) -> Void
  /// Opens a series from an author row or the author from a series byline.
  let onOpenCreator: (NavigationModel.Route) -> Void

  init(
    makeModel: @escaping () -> AuthorSeriesModel,
    authorSeed: String? = nil,
    coverClient: any ArtworkServing,
    paletteService: CoverPaletteService,
    finishedStatus: FinishedStatusStore,
    playback: PlaybackModel,
    actions: ItemActionsModel,
    onSelectItem: @escaping (ItemSummary, CoverImageView.Role, CGFloat) -> Void,
    onPresentReader: @escaping (String, String, ItemMediaCategory) -> Void,
    onSearch: @escaping (String) -> Void,
    onOpenCreator: @escaping (NavigationModel.Route) -> Void
  ) {
    self.makeModel = makeModel
    self.authorSeed = authorSeed
    self.coverClient = coverClient
    self.paletteService = paletteService
    self.finishedStatus = finishedStatus
    self.playback = playback
    self.actions = actions
    self.onSelectItem = onSelectItem
    self.onPresentReader = onPresentReader
    self.onSearch = onSearch
    self.onOpenCreator = onOpenCreator
    _homeWashProvider = State(
      initialValue: HomeWashProvider(
        service: paletteService,
        displaySize: Self.artworkDisplaySize,
        displayScale: 1,
        artworkRole: .homeCard))
    _washSources = State(initialValue: AuthorSeriesWashSourceStore())
  }

  private var model: AuthorSeriesModel {
    deferredModel.resolve(makeModel)
  }

  private var title: String {
    model.entity?.name ?? model.target.fallbackTitle
  }

  var body: some View {
    content
      .environment(
        \.bookZoomTransitionOccurrencePrefix,
        "author-series-\(bookZoomOccurrenceID.uuidString)"
      )
      .libraryOpenMilestones(
        .creator(model.target), isTitled: model.entity != nil, isPopulated: !model.sections.isEmpty
      )
      .onDisappear { homeWashProvider.retireAllScrollSources() }
      .background(WhirrColorToken.editorialBackground.color.ignoresSafeArea())
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        // Present from the first frame: the bar holds an item added mid-push until the push ends.
        // `content` keeps it there.
        if model.target.isSeriesDestination {
          ToolbarItem(placement: .principal) { seriesHeader }
        }
      }
      .onChange(of: model.sections) { _, sections in
        washSources.reconcile(sections)
      }
      .task {
        washSources.reconcile(model.sections)
      }
  }

  /// The list stays mounted in every state and the placeholders draw over it: replacing the page's
  /// root view mid-push makes the bar drop its principal item until the push ends.
  private var content: some View {
    list
      .scrollDisabled(model.state != .loaded)
      .overlay { placeholder }
  }

  @ViewBuilder
  private var placeholder: some View {
    switch model.state {
    case .loading:
      DelayedLoadingView(message: AuthorSeriesCopy.loadingMessage)
    case .empty:
      EmptyStateView(
        title: AuthorSeriesCopy.emptyTitle,
        message: AuthorSeriesCopy.emptyMessage(for: model.target),
        systemImage: AuthorSeriesCopy.emptySystemImage)
    case .filteredEmpty:
      EmptyStateView(
        title: AuthorSeriesCopy.filteredEmptyTitle,
        message: AuthorSeriesCopy.filteredEmptyMessage(for: model.target),
        systemImage: AuthorSeriesCopy.emptySystemImage)
    case .loaded:
      EmptyView()
    }
  }

  private var list: some View {
    ScrollView {
      // Rows draw their own hairlines and vertical padding, so they stack with no gap; cards keep
      // the gap between them.
      LazyVStack(alignment: .leading, spacing: drawsRows ? 0 : WhirrSpacing.xSmall) {
        if drawsRows {
          rowsContent
        } else {
          ForEach(displayGroups) { group in
            if group.leadingSectionID == standaloneHeaderSectionID {
              standaloneHeader
            }
            groupView(for: group)
          }
        }

        // More pages can be known while a filter still waits on the local snapshot; the placeholder
        // is showing then.
        if model.state == .loaded, model.hasMore {
          ProgressView()
            .frame(maxWidth: .infinity, minHeight: WhirrMetric.minimumTouchTarget)
            .accessibilityLabel(AuthorSeriesCopy.loadingMoreLabel)
            .onAppear { Task { await model.loadMore() } }
        }
      }
      .frame(maxWidth: rowMeasure)
      .frame(maxWidth: .infinity)
      // The vertical inset is the ends of the rhythm the inter-card spacing sets: without it the
      // first and last cards butt against the scroll edges while every interior gap stays even.
      .padding(.horizontal, WhirrSpacing.medium)
      .padding(.vertical, WhirrSpacing.xSmall)
    }
    .background(WhirrColorToken.editorialBackground.color.ignoresSafeArea())
    .onGeometryChange(for: CGFloat.self) {
      $0.size.width
    } action: {
      windowWidth = $0
    }
    .primaryScrollEdgeEffect(role: .titled)
    .onScrollPhaseChange { _, phase in
      homeWashProvider.setScrollInteractionActive(
        phase, source: homeWashProvider.scrollSource(for: .authorSeriesOuter))
    }
    // The cache pass has already persisted one variant-independent wash per covered item. Read all
    // visible card sources together so a warm author opens coloured on its first frame; only true
    // record misses continue through the cards' lazy visible requests above.
    .task(id: Set(washPreloadSubjects)) {
      await homeWashProvider.preloadCachedWashes(washPreloadSubjects)
    }
  }

  private var drawsRows: Bool {
    AuthorSeriesRowsPresentation.drawsRows(target: model.target)
  }

  private var directoryColumns: Int {
    guard horizontalSizeClass == .regular, !model.target.isSeriesDestination else { return 1 }
    return AuthorSeriesRowsPresentation.authorColumns(width: windowWidth, typeSize: typeSize)
  }

  private var rowMeasure: CGFloat {
    guard drawsRows, horizontalSizeClass == .regular else { return .infinity }
    return directoryColumns == 2 ? 2 * AdaptiveLayoutPresentation.readingMeasure + WhirrSpacing.medium : 760
  }

  private var rowsContent: some View {
    AuthorSeriesRowsContent(
      columns: directoryColumns, regular: horizontalSizeClass == .regular,
      layout: AuthorSeriesRowsPresentation.layout(for: model.sections, target: model.target),
      target: model.target,
      hasMore: model.hasMore,
      coverClient: coverClient,
      playbackProgress: model.playbackProgress(for:),
      finishedStatus: finishedStatus,
      playback: playback,
      actions: actions,
      onSelectItem: {
        if horizontalSizeClass == .regular {
          selectHomeCardItem($0)
        } else {
          onSelectItem($0, AuthorSeriesRowsPresentation.artworkRole, AuthorSeriesRowsPresentation.artworkDisplaySize)
        }
      },
      onPresentReader: onPresentReader,
      onSearch: onSearch,
      onOpenSeries: onOpenCreator)
  }

  private func selectHomeCardItem(_ item: ItemSummary) {
    onSelectItem(item, .homeCard, Self.artworkDisplaySize)
  }

  private var displayGroups: [AuthorSeriesDisplayGroup] {
    AuthorSeriesDisplayGroup.groups(for: model.sections)
  }

  /// Loose books share one grid, each drawing its own card; everything the projection still groups
  /// keeps a card that owns a grid of its own.
  @ViewBuilder
  private func groupView(for group: AuthorSeriesDisplayGroup) -> some View {
    switch group {
    case .looseBooks(let sections):
      AuthorSeriesStandaloneBookGrid(
        sections: sections,
        target: model.target,
        washSourceItemID: washSources.sourceItemID(for:),
        wash: wash(for:),
        coverClient: coverClient,
        playbackProgress: model.playbackProgress(for:),
        finishedStatus: finishedStatus,
        playback: playback,
        actions: actions,
        onSelectItem: selectHomeCardItem,
        onPresentReader: onPresentReader,
        onSearch: onSearch,
        onRequestWash: requestWash)
    case .card(let section):
      AuthorSeriesGridSection(
        section: section,
        target: model.target,
        hasMore: model.hasMore,
        sourceItemID: washSources.sourceItemID(for: section),
        wash: wash(for: section),
        coverClient: coverClient,
        playbackProgress: model.playbackProgress(for:),
        finishedStatus: finishedStatus,
        playback: playback,
        actions: actions,
        onSelectItem: selectHomeCardItem,
        onPresentReader: onPresentReader,
        onSearch: onSearch,
        onRequestWash: requestWash)
    }
  }

  /// Drawn above the first loose book, outside any card: it labels the run that follows rather than
  /// claiming, as a card heading would, that the books beneath it are one collection.
  private var standaloneHeader: some View {
    Text(AuthorSeriesCopy.standaloneHeading)
      .font(WhirrTypeToken.title.font)
      .foregroundStyle(WhirrColorToken.textPrimary.color)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, WhirrSpacing.xSmall)
      .padding(.top, WhirrSpacing.small)
      .accessibilityAddTraits(.isHeader)
  }

  private var standaloneHeaderSectionID: String? {
    AuthorSeriesCopy.standaloneHeaderSectionID(for: model.sections, target: model.target)
  }

  // The two lines share a single touch target in the compact navigation bar.
  @ViewBuilder
  private var seriesHeader: some View {
    if let author = seriesAuthor {
      Button {
        onOpenCreator(.authorName(name: author))
      } label: {
        seriesHeaderLabel(author: author)
      }
      .buttonStyle(.plain)
      .accessibilityHint("Opens the author’s library")
    } else {
      seriesHeaderLabel(author: nil)
    }
  }

  /// Holds the byline's line while loading, so the title does not move when the author arrives.
  private func seriesHeaderLabel(author: String?) -> some View {
    VStack(spacing: 0) {
      Text(title)
        .font(.headline)
        .foregroundStyle(WhirrColorToken.textPrimary.color)
      if author != nil || model.state == .loading {
        HStack(spacing: WhirrSpacing.xxSmall) {
          Text(author ?? " ")
            .font(.footnote.weight(.medium))
            .foregroundStyle(WhirrColorToken.textSecondary.color)
          Image(systemName: "chevron.forward")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
        }
        .opacity(author == nil ? 0 : 1)
      }
    }
    .lineLimit(1)
    .frame(minHeight: WhirrMetric.minimumTouchTarget)
    .contentShape(Rectangle())
  }

  private var seriesAuthor: String? {
    model.sections.first.flatMap { AuthorSeriesCopy.seriesSummary(for: $0) } ?? authorSeed
  }

  /// Author and series cards are server items by construction, so their subjects carry no
  /// artwork source of their own.
  private var washPreloadSubjects: [EditorialWashSubject] {
    // Rows draw no washes.
    guard drawsRows == false else { return [] }
    return model.sections.compactMap { washSources.sourceItemID(for: $0) }.map(washSubject(for:))
  }

  /// The source item is one of the screen's own rows, which carries the revision every other
  /// surface keys that item's cover by.
  private func washSubject(for sourceItemID: String) -> EditorialWashSubject {
    let row = model.sections.lazy.flatMap(\.rows).first { $0.entityID == sourceItemID }
    return .audiobookshelf(sourceItemID, revision: row?.artworkRevision ?? .unversioned)
  }

  private func wash(for section: AuthorSeriesSection) -> CoverWash {
    // A section with no cover sits at its shelf's weight.
    guard let sourceItemID = washSources.sourceItemID(for: section) else {
      return CoverWash.drainedNeutral
    }
    return homeWashProvider.wash(for: washSubject(for: sourceItemID))
  }

  private func requestWash(_ sourceItemID: String) {
    homeWashProvider.request(
      [washSubject(for: sourceItemID)],
      intent: .visible,
      displaySize: Self.artworkDisplaySize,
      displayScale: displayScale,
      artworkRole: .homeCard)
  }
}
