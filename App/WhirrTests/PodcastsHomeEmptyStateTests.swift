import AppModel
import Testing

@testable import Whirr

/// The podcasts-only Home's empty states: decided from what draws, not from followed shows.
@Suite("Podcasts-only Home empty states")
struct PodcastsHomeEmptyStateTests {
  private typealias Presentation = PodcastsViewPresentation

  /// What `PodcastsView.content` computes in the mode: draw, then the shared placeholder from
  /// "anything drawn", then the mode's refinement.
  private func placeholder(
    hidden: String?, order: String? = nil,
    continueListening: Bool = false, latest: Bool = false, smartLists: Bool = false,
    savedForLater: Bool = false, recentlyFinished: Bool = false, followedShowCount: Int?
  ) -> Presentation.Placeholder? {
    let visible = Presentation.visibleRootSections(
      hiddenSections: hidden, sectionOrder: order, scope: .podcastsOnly)
    let drawn = Presentation.drawnRootSections(
      visible: visible,
      hasContinueListening: continueListening,
      hasLatestEpisodes: latest,
      hasSmartLists: smartLists,
      hasSavedForLater: savedForLater,
      hasRecentlyFinished: recentlyFinished,
      showsSectionIsReachable: (followedShowCount ?? 0) > 0,
      scope: .podcastsOnly)
    let base = Presentation.placeholder(
      continueListening: .loaded,
      latestEpisodes: .loaded,
      shows: .empty,
      hasContent: drawn.isEmpty == false)
    return Presentation.podcastsOnlyPlaceholder(
      base, followedShowCount: followedShowCount, visibleSectionsAreEmpty: visible.isEmpty)
  }

  @Test("quiet feeds under the default sections read as caught up, not a blank page")
  func quietCollectionIsCaughtUp() {
    #expect(placeholder(hidden: nil, followedShowCount: 3) == .caughtUp)
  }

  @Test("recently finished episodes are content under the default sections")
  func recentlyFinishedIsContent() {
    #expect(placeholder(hidden: nil, recentlyFinished: true, followedShowCount: 3) == nil)
  }

  @Test("a visible Your Shows with quiet feeds is content, as before")
  func visibleShowsAreContent() {
    #expect(placeholder(hidden: "", followedShowCount: 3) == nil)
  }

  @Test("every section hidden offers Edit Home Sections, even with episodes to play")
  func allHiddenOffersEditing() {
    let everything = "continueListening,latestEpisodes,smartLists,recentlyFinished,yourShows,savedForLater"
    #expect(
      placeholder(hidden: everything, latest: true, followedShowCount: 3) == .allSectionsHidden)
  }

  @Test("no follows keeps the first-run empty state, whatever is hidden")
  func noFollowsStaysFirstRun() {
    #expect(placeholder(hidden: nil, followedShowCount: 0) == .empty)
    let everything = "continueListening,latestEpisodes,smartLists,recentlyFinished,yourShows,savedForLater"
    #expect(placeholder(hidden: everything, followedShowCount: 0) == .empty)
  }

  @Test("an unread followed-shows projection is loading, never onboarding")
  func unreadCollectionIsLoading() {
    #expect(placeholder(hidden: nil, followedShowCount: nil) == .loading)
  }

  @Test("saved episodes are Home content even with no follows")
  func savedForLaterCounts() {
    #expect(placeholder(hidden: "", savedForLater: true, followedShowCount: 0) == nil)
  }

  @Test("episodes to play draw normally")
  func episodesDraw() {
    #expect(placeholder(hidden: nil, latest: true, followedShowCount: 3) == nil)
  }

  @Test("loading and error pass through the refinement unchanged")
  func loadingAndErrorStand() {
    for base: Presentation.Placeholder? in [.loading, .error(action: .retry), nil] {
      #expect(
        Presentation.podcastsOnlyPlaceholder(
          base, followedShowCount: 4, visibleSectionsAreEmpty: true) == base)
    }
  }

  @Test("both new states take taps, so their action fires")
  func newStatesTakeTaps() {
    #expect(Presentation.Placeholder.caughtUp.allowsHitTesting(emptyStateHasActions: false))
    #expect(
      Presentation.Placeholder.allSectionsHidden.allowsHitTesting(emptyStateHasActions: false))
    #expect(Presentation.caughtUpEmptyState.actionLabel == Presentation.openLibraryActionLabel)
    #expect(
      Presentation.allSectionsHiddenEmptyState.actionLabel
        == Presentation.editHomeSectionsActionLabel)
  }
}
