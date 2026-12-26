import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI
import SyncEngine
import UIKit

/// Library search over `SearchModel`'s sectioned, local-first state. Idle-screen recents are
/// `SearchIdleView` and the sectioned results list is `SearchResultsList`, each in its own file so
/// they are testable without this file's `.searchable` plumbing.
struct SearchView: View {
  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif
  @Bindable var model: SearchModel
  let library: any LibraryReading
  let coverClient: any ArtworkServing
  /// Downloaded/offline badges. One screen-wide projection, read synchronously per row, never a
  /// per-row observation.
  let downloadStatus: DownloadStatusStore
  let finishedStatus: FinishedStatusStore
  /// One screen-scoped model behind every row's long-press menu.
  let actions: ItemActionsModel
  let playback: PlaybackModel
  let onSelect: (ItemSummary) -> Void
  /// Optional source-aware handoff used by the shell. Keeping `onSelect` preserves the harness
  /// and other App compositions that do not participate in the zoom transition.
  var onSelectWithSource: ((ItemSummary, BookZoomTransitionSource?) -> Void)? = nil
  /// An author/series row's destination, pushed by the caller (`LibraryShellView`) like
  /// `onSelect`, so this view never needs the shared `NavigationModel`.
  let onSelectRoute: (NavigationModel.Route) -> Void
  /// An episode result opens the episode card, falling back to `onSelect`'s show push only when
  /// `SearchResultsList` can't build a ref from the row.
  let onSelectEpisode: (String, String) -> Void
  /// Opens the reader for an ebook row's long-press Read entry. Threaded from `LibraryShellView`
  /// like `onSelect`.
  let onPresentReader: (String, String, ItemMediaCategory) -> Void
  let onSearch: (String) -> Void
  /// Followed direct feeds, searched locally beside the library. `nil` when native subscriptions
  /// are off. Only its local read is used; Apple's directory comes through `directory`.
  var directFeeds: PodcastSearchModel? = nil
  /// A direct feed's show page is the native show route, not `onSelect`'s library item.
  var onSelectDirectFeedShow: ((ItemSummary) -> Void)? = nil
  /// The podcast directory behind the Include Podcast Directory checkbox. `nil` when native
  /// subscriptions are off, which draws no checkbox and this screen exactly as before. Nothing
  /// reaches Apple until the listener ticks, and each tick covers the current query alone.
  var directory: AddFeedModel? = nil
  /// Colours the directory's show preview. Needed only with `directory`.
  var paletteService: CoverPaletteService? = nil

  /// The field belongs to this screen, the only one that renders search results. `Tab`'s
  /// `role: .search` integrates it with the tab bar; declaring it on the tab container instead
  /// gives every other tab's navigation bar a copy.
  @State private var queryText = ""
  @FocusState private var searchIsFocused: Bool
  @Environment(\.displayScale) private var displayScale
  /// `parentItemID -> show title` for the `.episode` rows on screen, resolved live via
  /// `library.observeItems(ids:)`. Kept here rather than in `SearchModel` because naming a show
  /// against a row is presentation, not search pipeline.
  @State private var episodeShowTitles: [String: String] = [:]
  /// Per-section in-flight tracking for the load-more control, since `SearchModel.loadMore`
  /// exposes no loading flag (see `SearchViewPresentation.isLoadingMore`).
  @State private var loadingSections: Set<SearchResultKind> = []
  /// The last result set, kept so a search that briefly has nothing local to show dims it rather
  /// than replacing it with a spinner. See `SearchViewPresentation.keepsHeldResults(in:)`.
  @State private var heldResults: SearchViewPresentation.ResultSet?

  var body: some View {
    #if DEBUG
      let _ = renderProbe?.count("SearchView")
    #endif
    content
      .navigationTitle("Search")
      .searchable(
        text: $queryText, prompt: Text(SearchViewPresentation.idlePrompt)
      )
      .background(SearchPromptContrast())
      .searchFocused($searchIsFocused)
      // Selecting the tab activates search, and by default an active search hides the bar, so
      // the shell's funnel and gear drew for a few frames and then faded on every visit. Keeping
      // the bar also leaves the funnel reachable while searching, which is what it filters.
      .searchPresentationToolbarBehavior(.avoidHidingContent)
      .onSubmit(of: .search) { model.submitSearch() }
      .onChange(of: queryText) { _, newValue in
        guard
          SearchViewPresentation.shouldPushFieldTextToModel(
            fieldText: newValue, modelQuery: model.query)
        else { return }
        model.updateQuery(newValue)
      }
      .onChange(of: model.query, initial: true) { oldValue, newValue in
        if queryText != newValue { queryText = newValue }
        // Any new query (typing, a recent, `showSearch`) withdraws the last tick. A filter rerun
        // keeps the query, so it never sends Apple a new request.
        if oldValue != newValue { directory?.clearQueryAfterAnyCommit() }
        // One sync point for typing, a recent and `showSearch`, so the two never disagree.
        if let directFeeds, directFeeds.query != newValue { directFeeds.updateQuery(newValue) }
      }
      .onChange(of: directory?.directoryFollowingURL) { previous, current in
        // A show followed from the directory joins the direct feeds' local results.
        guard let previous, current == nil, directory?.isDirectoryResultFollowed(previous) == true,
          let directFeeds, directFeeds.query.isEmpty == false
        else { return }
        directFeeds.updateQuery(directFeeds.query)
      }
      // One alert for the whole list, not one attached to every row.
      .itemActionErrorAlert(actions)
    // No toolbar here: `LibraryShellView.rootToolbar` supplies the funnel from
    // `rootToolbarTrailingOrder`, the declaration that places the Library's. A `.primaryAction`
    // item declared here beside the shell's `.topBarTrailing` gear reverses the control order.
  }

  /// Crossfaded on the phase, not the state, so rows arriving inside one result set (local first,
  /// then the server's) update in place instead of dissolving.
  private var content: some View {
    phaseContent
      .stateCrossfade(on: contentPhase)
      .onChange(of: model.state, initial: true) { _, state in
        holdResults(from: state)
      }
  }

  private var contentPhase: SearchViewPresentation.ContentPhase {
    if shownResults != nil || directoryTerm != nil { return .results }
    return SearchViewPresentation.contentPhase(for: model.state, hasHeldResults: heldResults != nil)
  }

  private var directFeedResults: SearchViewPresentation.DirectFeedResults? {
    SearchViewPresentation.directFeedResults(
      directFeeds?.state, filtersActive: model.filters.isActive)
  }

  /// The server's own list (fresh or held), else the direct feeds alone when only they matched.
  private var shownResults: (results: SearchViewPresentation.ResultSet, isHeld: Bool)? {
    if let shown = SearchViewPresentation.shownResults(
      for: model.state, query: model.query, held: heldResults)
    {
      return shown
    }
    return SearchViewPresentation.directFeedsOnlyResults(
      for: model.state, hasDirectFeeds: directFeedResults != nil
    ).map { ($0, false) }
  }

  /// The result list is one branch whatever state feeds it (exact, close or held), so its identity,
  /// scroll position and artwork prefetcher survive a new query, and only its content and dimming
  /// change.
  @ViewBuilder
  private var phaseContent: some View {
    if let directory, let paletteService, let term = directoryTerm {
      directoryHostedList(directory: directory, paletteService: paletteService, term: term)
    } else if let shown = shownResults {
      resultsList(sections: shown.results.sections, banner: shown.results.banner)
        .opacity(shown.isHeld ? SearchViewPresentation.heldResultsOpacity : 1)
        .allowsHitTesting(shown.isHeld == false)
        .accessibilityHidden(shown.isHeld)
        .overlay(alignment: .top) {
          if shown.isHeld {
            ProgressView()
              .padding(.top, WhirrSpacing.large)
              .accessibilityLabel(SearchViewPresentation.searchingMessage)
          }
        }
    } else {
      statusContent
    }
  }

  /// Every state that is not a result list.
  @ViewBuilder
  private var statusContent: some View {
    switch model.state {
    case .idle:
      SearchIdleView(
        recents: model.recents,
        onSelectRecent: { model.selectRecent($0) },
        onClearRecent: { model.clearRecent($0) },
        onClearRecents: { model.clearRecents() })
    case .queryTooShort:
      HintStateView(message: SearchCopy.queryTooShortMessage)
    case .link:
      HintStateView(message: SearchCopy.linkMessage)
    case .searching, .results, .closeMatches:
      // `.searching` with nothing held; result states never reach here (`shownResults`).
      LoadingStateView(message: SearchViewPresentation.searchingMessage)
    case .empty:
      emptyState
    case .emptyUnreachable:
      ErrorStateView(
        title: SearchViewPresentation.serverUnreachableTitle,
        message: SearchViewPresentation.serverUnreachableMessage,
        systemImage: SearchViewPresentation.serverUnreachableSystemImage,
        retryTitle: SearchViewPresentation.retryLabel,
        retryAction: { model.updateQuery(model.query) })
    }
  }

  /// The term the checkbox would send, or `nil` where no checkbox shows.
  private var directoryTerm: String? {
    SearchViewPresentation.directoryTerm(
      for: model.state, query: model.query, isAvailable: directory != nil && paletteService != nil)
  }

  /// One list whenever the checkbox shows: searching, zero matches and an unreachable
  /// server are rows above the library's sections, so the checkbox and Apple's rows stay in the
  /// same scroll view through every library state.
  private func directoryHostedList(
    directory: AddFeedModel, paletteService: CoverPaletteService, term: String
  ) -> some View {
    let shown = shownResults
    let status = SearchViewPresentation.libraryStatus(
      for: model.state, hasShownResults: shown != nil, isHeld: shown?.isHeld ?? false,
      filtersActive: model.filters.isActive)
    return PodcastDirectoryHost(
      model: directory, artworkClient: coverClient, paletteService: paletteService,
      openShow: openFollowedShow
    ) { host in
      resultsList(
        sections: shown?.results.sections ?? [], banner: shown?.results.banner,
        isHeld: shown?.isHeld ?? false,
        libraryStatus: status.map { status in
          SearchLibraryStatusContent(
            status: status, onClearFilters: { model.clearFilters() },
            onRetry: { model.updateQuery(model.query) })
        },
        directory: SearchDirectoryContent(
          discovery: directory, host: host, term: term, filtersActive: model.filters.isActive,
          onInclude: { searchIsFocused = false }))
    }
  }

  private func holdResults(from state: SearchModel.State) {
    if let fresh = SearchViewPresentation.resultSet(for: state, query: model.query) {
      heldResults = fresh
    } else if SearchViewPresentation.keepsHeldResults(in: state) == false {
      heldResults = nil
    }
  }

  /// The results list for exact and close-match sets alike, so a close-match episode still
  /// resolves its show's name through the `.task` below (else it reads "Unknown show") and every
  /// row tap leaves through `navigatingAway`.
  private func resultsList(
    sections: [SearchSection], banner: String?, isHeld: Bool = false,
    libraryStatus: SearchLibraryStatusContent? = nil, directory: SearchDirectoryContent? = nil
  ) -> some View {
    SearchResultsList(
      sections: sections,
      banner: banner,
      coverClient: coverClient,
      downloadStatus: downloadStatus,
      finishedStatus: finishedStatus,
      actions: actions,
      playback: playback,
      showTitles: episodeShowTitles,
      loadingSections: loadingSections,
      onSelectItem: { item, source in
        // Source is captured at tap time, before the focus-resignation turn. The shell's selection
        // callback owns palette/preflight scheduling.
        navigatingAway {
          if let onSelectWithSource {
            onSelectWithSource(item, source)
          } else {
            onSelect(item)
          }
        }
      },
      onSelectRoute: { route in navigatingAway { onSelectRoute(route) } },
      onSelectEpisode: { itemID, episodeID in
        navigatingAway { onSelectEpisode(itemID, episodeID) }
      },
      onPresentReader: { itemID, title, category in
        navigatingAway { onPresentReader(itemID, title, category) }
      },
      onSearch: onSearch,
      onLoadMore: { section in
        loadingSections.insert(section)
        await model.loadMore(section: section)
        loadingSections.remove(section)
      },
      directFeeds: directFeedsContent,
      directory: directory,
      libraryStatus: libraryStatus,
      isHeld: isHeld
    )
    .task(id: SearchViewPresentation.episodeParentItemIDs(sections)) {
      await resolveEpisodeShowTitles(for: sections)
    }
  }

  private var directFeedsContent: SearchDirectFeedsContent? {
    guard let directFeeds, let results = directFeedResults else { return nil }
    return SearchDirectFeedsContent(
      results: results,
      hasMoreEpisodes: directFeeds.hasMoreEpisodes,
      isLoadingMoreEpisodes: directFeeds.isLoadingMoreEpisodes,
      onLoadMoreEpisodes: { directFeeds.loadMoreEpisodes() },
      onSelectShow: { show in navigatingAway { (onSelectDirectFeedShow ?? onSelect)(show) } },
      onSelectEpisode: { itemID, episodeID in
        navigatingAway { onSelectEpisode(itemID, episodeID) }
      })
  }

  /// Offers to clear filters only when one is narrowing the query. The copy is
  /// `LibraryFilterCopy`'s, so both screens name the engaged dimensions the same way.
  @ViewBuilder
  private var emptyState: some View {
    if model.filters.isActive {
      ContentUnavailableView {
        Label(SearchCopy.emptyResultsTitle, systemImage: "magnifyingglass")
      } description: {
        Text(SearchCopy.emptyResultsMessage(for: model.query))
        Text(LibraryFilterCopy.filteredEmptyMessage(for: model.filters))
      } actions: {
        Button(LibraryFilterCopy.clearFiltersLabel) { model.clearFilters() }
          .accessibilityIdentifier(LibraryAccessibilityID.clearFiltersButton)
      }
    } else {
      EmptyStateView(
        title: SearchCopy.emptyResultsTitle,
        message: SearchCopy.emptyResultsMessage(for: model.query),
        systemImage: "magnifyingglass")
    }
  }

  /// A show followed from a directory page opens as any other show pushed from Search does.
  private var openFollowedShow: (String) -> Void {
    { itemID in navigatingAway { onSelectRoute(.podcastShow(itemID: itemID)) } }
  }

  /// Puts the search field away, then hands off to the caller's navigation a turn later. See
  /// `SearchViewPresentation.resignsFocusBeforeNavigating` and `navigationWaitsForFocusResignation`
  /// for why. `onSearch` skips this: it re-runs the query on this screen, so the field stays live.
  private func navigatingAway(_ navigate: @escaping () -> Void) {
    guard SearchViewPresentation.resignsFocusBeforeNavigating else {
      navigate()
      return
    }
    searchIsFocused = false
    guard SearchViewPresentation.navigationWaitsForFocusResignation else {
      navigate()
      return
    }
    Task {
      await Task.yield()
      navigate()
    }
  }

  /// One-shot resolve: takes the first emission off `observeItems(ids:)` rather than following the
  /// stream, since a show's title changing while its episode is on screen isn't worth an open
  /// observation.
  private func resolveEpisodeShowTitles(for sections: [SearchSection]) async {
    let parentItemIDs = SearchViewPresentation.episodeParentItemIDs(sections)
    guard parentItemIDs.isEmpty == false else { return }
    for await resolved in library.observeItems(ids: parentItemIDs) {
      guard Task.isCancelled == false else { return }
      episodeShowTitles = Dictionary(
        uniqueKeysWithValues: resolved.map { ($0.serverItemId, $0.title) })
      break
    }
  }
}

/// UIKit discards SwiftUI foreground styles when it converts a searchable prompt to a string.
/// Only style the navigation item's own field, leaving the native search interaction intact.
struct SearchPromptContrast: UIViewControllerRepresentable {
  func makeUIViewController(context: Context) -> Controller { Controller() }

  func updateUIViewController(_ controller: Controller, context: Context) {
    controller.view.setNeedsLayout()
  }

  final class Controller: UIViewController {
    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      applyColor()
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      applyColor()
    }

    private func applyColor() {
      var host = parent
      while let current = host {
        if let field = current.navigationItem.searchController?.searchBar.searchTextField,
          let prompt = field.placeholder, !prompt.isEmpty
        {
          let styled = NSAttributedString(string: prompt, attributes: [.foregroundColor: UIColor(AppChrome.promptInk)])
          if field.attributedPlaceholder != styled { field.attributedPlaceholder = styled }
          return
        }
        host = current.parent
      }
    }
  }
}
