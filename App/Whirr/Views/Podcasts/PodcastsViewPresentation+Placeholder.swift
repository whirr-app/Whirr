import AppModel
import Persistence

/// Which loading, empty or error state the Podcasts root shows, and where it sits.
nonisolated extension PodcastsViewPresentation {
  /// The full-screen loading state belongs to a screen with nothing at all to show yet, so it
  /// requires all three models to still be loading. Gating on "any model is loading" instead
  /// would let the slowest source blank out sections that already have content.
  static func isLoading(
    continueListening: HomeModel.State,
    latestEpisodes: HomeMoreModel.State,
    shows: PodcastShowsModel.State
  ) -> Bool {
    continueListening == .loading && latestEpisodes == .loading && shows == .loading
  }

  nonisolated enum PlaceholderAction: Equatable {
    case retry

    var label: String { "Retry" }
  }

  /// The root always owns one vertical scroll surface. A failed shows observation only becomes a
  /// full-screen state when neither of the other two podcast projections has anything to render.
  nonisolated enum Placeholder: Equatable {
    case loading
    case empty
    case error(action: PlaceholderAction)
    /// The podcasts-only Home with followed shows and nothing to draw: offers Open Library.
    case caughtUp
    /// The podcasts-only Home with every section hidden: offers Edit Home Sections.
    case allSectionsHidden

    /// Loading and a bare empty state let every touch through to the scroll host for
    /// pull-to-refresh. A placeholder with buttons must take hits, or they never fire: the error's
    /// Retry, and an empty state offering actions. Its clear space still passes pulls through.
    func allowsHitTesting(emptyStateHasActions: Bool) -> Bool {
      switch self {
      case .loading: false
      case .empty: emptyStateHasActions
      case .error, .caughtUp, .allSectionsHidden: true
      }
    }

    var action: PlaceholderAction? {
      if case .error(let action) = self { return action }
      return nil
    }
  }

  /// Whether the connected root has anything that rules out its empty state, which is drawn over
  /// the sections. Every kind of section must count here.
  static func hasRootContent(
    hasContinueListening: Bool,
    hasLatestEpisodes: Bool,
    hasSmartLists: Bool,
    hasUpNext: Bool,
    hasSavedForLater: Bool,
    hasRecentlyFinished: Bool,
    showsSectionIsReachable: Bool
  ) -> Bool {
    hasContinueListening || hasLatestEpisodes || hasSmartLists || hasUpNext || hasSavedForLater
      || hasRecentlyFinished || showsSectionIsReachable
  }

  static func placeholder(
    continueListening: HomeModel.State,
    latestEpisodes: HomeMoreModel.State,
    shows: PodcastShowsModel.State,
    hasContent: Bool
  ) -> Placeholder? {
    placeholder(
      for: .all,
      continueListening: continueListening,
      latestEpisodes: latestEpisodes,
      shows: shows,
      hasContent: hasContent)
  }

  static func placeholder(
    for filter: Filter,
    continueListening: HomeModel.State,
    latestEpisodes: HomeMoreModel.State,
    shows: PodcastShowsModel.State,
    nativeShows: NativePodcastShowsModel.State = .empty,
    rssDownloadsHaveLoaded: Bool = true,
    nativeSubscriptionsEnabled: Bool = true,
    hasIncludedPodcastLibrary: Bool = true,
    hasContent: Bool
  ) -> Placeholder? {
    let nativeRows = Self.nativeShows(in: nativeShows)
    let serverRows = PodcastsViewPresentation.shows(in: shows)
    let showsStatus = showsSectionStatus(
      nativeShows: nativeRows,
      nativeState: nativeShows,
      serverShows: serverRows,
      serverState: shows,
      nativeSubscriptionsEnabled: nativeSubscriptionsEnabled,
      hasIncludedPodcastLibrary: hasIncludedPodcastLibrary)

    switch filter {
    case .all:
      if hasContent == false {
        // Keep the root's original empty-screen barrier for the two episode shelves: an empty
        // show projection does not prove that there is no Podcasts content while either shelf is
        // still observing. Disabled native and excluded server projections are already reported
        // as settled by `showsSectionStatus`, so they do not hold this barrier open.
        if showsStatus == .loading || continueListening == .loading || latestEpisodes == .loading {
          return .loading
        }
      }
      guard hasContent == false else { return nil }
      return showsStatus == .error ? .error(action: .retry) : .empty

    case .yourShows:
      if showsStatus == .loading, hasContent == false { return .loading }
      if showsStatus == .error { return .error(action: .retry) }
      return hasContent ? nil : .empty

    case .downloaded:
      guard hasContent == false else { return nil }
      let nativeLoading = nativeSubscriptionsEnabled && nativeShows == .loading
      let serverLoading = hasIncludedPodcastLibrary && Self.serverStateIsLoading(shows)
      if serverLoading || nativeLoading || rssDownloadsHaveLoaded == false {
        return .loading
      }
      if hasIncludedPodcastLibrary, shows == .error { return .error(action: .retry) }
      return .empty
    }
  }

  /// The podcasts-only Home refines an `.empty` decided from what actually draws. Followed shows
  /// do not count as Home content there: Library holds the collection, and Your Shows starts
  /// hidden, so a listener whose feeds are all quiet would otherwise get a blank page.
  /// Precedence: loading and error stand; an unread followed-shows projection is loading, never
  /// empty (it would offer onboarding to someone who follows shows); no follows keeps the
  /// first-run empty state; then every section hidden; then nothing to play.
  static func podcastsOnlyPlaceholder(
    _ base: Placeholder?,
    followedShowCount: Int?,
    visibleSectionsAreEmpty: Bool
  ) -> Placeholder? {
    guard base == .empty else { return base }
    guard let followedShowCount else { return .loading }
    guard followedShowCount > 0 else { return .empty }
    return visibleSectionsAreEmpty ? .allSectionsHidden : .caughtUp
  }

  private static func nativeShows(in state: NativePodcastShowsModel.State) -> [ItemSummary] {
    switch state {
    case .loaded(let snapshot): snapshot.shows
    case .loading, .empty: []
    }
  }
}
