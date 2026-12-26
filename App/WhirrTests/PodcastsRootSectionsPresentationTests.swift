import AppModel
import Persistence
import Testing

@testable import Whirr

@Suite("Podcasts root sections")
struct PodcastsRootSectionsPresentationTests {
  private func drawn(
    hidden: String = "", order: String = "",
    continueListening: Bool = true, latest: Bool = true, smartLists: Bool = true,
    shows: Bool = true, upNext: Bool = false, recentlyFinished: Bool = false,
    savedForLater: Bool = false
  ) -> [PodcastsRootSection] {
    PodcastsViewPresentation.drawnRootSections(
      visible: PodcastsViewPresentation.visibleRootSections(
        hiddenSections: hidden, sectionOrder: order),
      hasContinueListening: continueListening,
      hasLatestEpisodes: latest,
      hasSmartLists: smartLists,
      hasUpNext: upNext,
      hasSavedForLater: savedForLater,
      hasRecentlyFinished: recentlyFinished,
      showsSectionIsReachable: shows)
  }

  @Test("default preferences draw the sections in their default order, Smart Lists before shows")
  func defaultLayoutPlacesSmartListsBeforeShows() {
    #expect(drawn() == [.continueListening, .latestEpisodes, .smartLists, .yourShows])
    #expect(
      drawn(smartLists: false) == [.continueListening, .latestEpisodes, .yourShows])
  }

  @Test("the connected layout leads with Up Next when the queue has entries")
  func connectedDrawsUpNextFirst() {
    #expect(
      drawn(upNext: true)
        == [.upNext, .continueListening, .latestEpisodes, .smartLists, .yourShows])
    #expect(drawn(hidden: "upNext", upNext: true).contains(.upNext) == false)
  }

  @Test("a hidden section is not drawn")
  func hiddenSectionsAreNotDrawn() {
    #expect(drawn(hidden: "latestEpisodes") == [.continueListening, .smartLists, .yourShows])
    #expect(drawn(hidden: "continueListening,smartLists,yourShows") == [.latestEpisodes])
  }

  @Test("the stored order is honoured")
  func orderIsHonoured() {
    #expect(
      drawn(order: "yourShows,continueListening,latestEpisodes")
        == [.yourShows, .continueListening, .latestEpisodes, .smartLists])
  }

  @Test("an empty section is not drawn, whatever its position")
  func emptySectionsAreSkipped() {
    #expect(
      drawn(order: "yourShows,latestEpisodes", continueListening: false, smartLists: false)
        == [.yourShows, .latestEpisodes])
  }

  @Test("a stale or unknown stored order still draws every section")
  func staleOrderNeverHides() {
    #expect(
      Set(
        drawn(
          hidden: "removedSection", order: "removedSection,yourShows", upNext: true,
          recentlyFinished: true, savedForLater: true))
        == Set(PodcastsRootSectionScope.connected.defaultOrder))
  }

  @Test("the Smart Lists section's title is its heading")
  func smartListsTitle() {
    #expect(
      PodcastsViewPresentation.rootSectionTitle(.smartLists) == SmartListsPresentation.sectionTitle)
  }

  @Test func historyOnlyAppearsWithContentAndRespectsVisibility() {
    for scope in PodcastsRootSectionScope.allCases {
      let visible = PodcastsViewPresentation.drawnRootSections(
        visible: scope.defaultOrder, hasContinueListening: false, hasLatestEpisodes: false,
        hasSmartLists: false, hasRecentlyFinished: true, showsSectionIsReachable: false, scope: scope)
      #expect(visible == [.recentlyFinished])
      #expect(PodcastsViewPresentation.rootSectionTitle(.recentlyFinished) == "Recently Finished")
      #expect(
        !PodcastsViewPresentation.visibleRootSections(
          hiddenSections: "recentlyFinished", sectionOrder: "", scope: scope
        ).contains(.recentlyFinished))
    }
  }

  // MARK: - Podcasts-only scope

  private func drawnInMode(
    hidden: String? = "", order: String? = "", savedForLater: Bool = true,
    recentlyFinished: Bool = true
  ) -> [PodcastsRootSection] {
    PodcastsViewPresentation.drawnRootSections(
      visible: PodcastsViewPresentation.visibleRootSections(
        hiddenSections: hidden, sectionOrder: order, scope: .podcastsOnly),
      hasContinueListening: true,
      hasLatestEpisodes: true,
      hasSmartLists: true,
      hasUpNext: true,
      hasSavedForLater: savedForLater,
      hasRecentlyFinished: recentlyFinished,
      showsSectionIsReachable: true,
      scope: .podcastsOnly)
  }

  @Test("an untouched mode leads with listening and leaves the collection previews to Library")
  func modeDefaultLayout() {
    #expect(
      drawnInMode(hidden: nil, order: nil)
        == [.continueListening, .latestEpisodes, .smartLists, .recentlyFinished])
  }

  @Test("with every section shown, the mode draws all six in its default order")
  func modeEverythingShown() {
    #expect(
      drawnInMode() == [
        .continueListening, .latestEpisodes, .smartLists, .recentlyFinished, .savedForLater,
        .yourShows,
      ])
  }

  @Test("the mode never draws Up Next, which is its own tab, whatever is stored")
  func modeNeverDrawsUpNext() {
    for order in ["", "upNext", "upNext,smartLists"] {
      #expect(drawnInMode(order: order).contains(.upNext) == false)
    }
    #expect(PodcastsRootSectionScope.podcastsOnly.contains(.upNext) == false)
  }

  @Test("Saved for Later and Recently Finished draw only when they have entries")
  func modeSectionsNeedContent() {
    #expect(
      drawnInMode(savedForLater: false, recentlyFinished: false)
        == [.continueListening, .latestEpisodes, .smartLists, .yourShows])
  }

  @Test("the mode honours its own hidden set and order")
  func modeHiddenAndOrder() {
    #expect(
      drawnInMode(hidden: "upNext,savedForLater", order: "smartLists")
        == [.smartLists, .continueListening, .latestEpisodes, .recentlyFinished, .yourShows])
  }

  @Test("the connected layout draws Saved for Later above Your Shows once something is saved")
  func connectedDrawsSavedForLater() {
    #expect(
      drawn(upNext: true, savedForLater: true)
        == [.upNext, .continueListening, .latestEpisodes, .smartLists, .savedForLater, .yourShows])
    #expect(drawn(savedForLater: false).contains(.savedForLater) == false)
    #expect(drawn(hidden: "savedForLater", savedForLater: true).contains(.savedForLater) == false)
  }

  @Test("the podcasts-only layout never draws Up Next, even when told it has content")
  func podcastsOnlyNeverDrawsUpNext() {
    let forced = PodcastsViewPresentation.drawnRootSections(
      visible: [.upNext, .savedForLater, .yourShows],
      hasContinueListening: true, hasLatestEpisodes: true, hasSmartLists: true,
      hasUpNext: true, hasSavedForLater: true, showsSectionIsReachable: true,
      scope: .podcastsOnly)
    #expect(forced == [.savedForLater, .yourShows])
  }

  @Test("the mode's two sections are titled as their headings")
  func modeTitles() {
    #expect(PodcastsViewPresentation.rootSectionTitle(.upNext) == "Up Next")
    #expect(PodcastsViewPresentation.rootSectionTitle(.savedForLater) == HomeCopy.savedForLaterTitle)
  }

  // MARK: - Up Next preview and Continue Listening dedupe

  private func queueItem(
    _ id: Int64, episode: String, tombstone: Bool = false
  ) throws -> ListeningQueueItem {
    ListeningQueueItem(
      id: id, position: Int(id),
      identity: try #require(ListeningIdentity.podcastEpisode(itemID: "show", episodeID: episode)),
      primaryTitle: "Episode \(episode)", secondaryTitle: "Show", category: .podcast,
      isTombstone: tombstone)
  }

  private func continueItem(item: String, episode: String?) -> HomeItem {
    HomeItem(
      serverItemId: item, title: "Title", author: nil, category: .podcast,
      durationSeconds: nil, progressSeconds: 0, ebookProgress: 0, isFinished: false,
      addedAt: nil, isDownloaded: false, episodeID: episode, episodeTitle: nil)
  }

  @Test("Up Next previews the first three playable entries")
  func upNextPreviewLimit() throws {
    let items = [
      try queueItem(1, episode: "a"), try queueItem(2, episode: "b", tombstone: true),
      try queueItem(3, episode: "c"), try queueItem(4, episode: "d"), try queueItem(5, episode: "e"),
    ]
    #expect(PodcastsViewPresentation.upNextPreview(items).map(\.id) == [1, 3, 4])
    #expect(PodcastsViewPresentation.upNextPreview([]).isEmpty)
  }

  @Test("Clearing Up Next retains the presenting preview until sheet dismissal completes")
  func clearedQueueDismissal() throws {
    let preview = PodcastsViewPresentation.upNextPreview([try queueItem(1, episode: "a")])
    let dismissing = PodcastsViewPresentation.upNextPreview([], presentedRows: preview)
    #expect(dismissing.map(\.id) == [1])
    #expect(PodcastsViewPresentation.upNextPreview([], presentedRows: nil).isEmpty)
  }

  @Test("Continue Listening drops an entry whose show and episode are in Up Next")
  func continueListeningDedupe() throws {
    let queued = [try #require(ListeningIdentity.podcastEpisode(itemID: "show", episodeID: "a"))]
    let items = [
      continueItem(item: "show", episode: "a"),
      continueItem(item: "show", episode: "b"),
      continueItem(item: "other", episode: "a"),
    ]
    let kept = PodcastsViewPresentation.continueListening(items, excluding: queued)
    #expect(kept.map(\.episodeID) == ["b", "a"])
    #expect(kept.map(\.serverItemId) == ["show", "other"])
  }

  /// The empty state is drawn over the sections, so any one section must rule it out.
  @Test("each kind of section rules out the empty state on its own", arguments: 0..<7)
  func anySectionIsRootContent(index: Int) {
    #expect(hasRootContent(only: index))
  }

  @Test("no sections leaves the empty state")
  func noSectionsIsNotRootContent() {
    #expect(hasRootContent(only: nil) == false)
  }

  private func hasRootContent(only index: Int?) -> Bool {
    PodcastsViewPresentation.hasRootContent(
      hasContinueListening: index == 0, hasLatestEpisodes: index == 1, hasSmartLists: index == 2,
      hasUpNext: index == 3, hasSavedForLater: index == 4, hasRecentlyFinished: index == 5,
      showsSectionIsReachable: index == 6)
  }

  @Test("an audiobook entry matches only an audiobook identity with no episode")
  func continueListeningDedupeAudiobook() throws {
    let book = try #require(ListeningIdentity.audiobook(itemID: "show"))
    let items = [continueItem(item: "show", episode: nil), continueItem(item: "show", episode: "a")]
    let kept = PodcastsViewPresentation.continueListening(items, excluding: [book])
    #expect(kept.map(\.episodeID) == ["a"])
  }

  @Test("with nothing in Up Next, Continue Listening is untouched")
  func continueListeningWithoutUpNext() {
    let items = [continueItem(item: "show", episode: "a")]
    #expect(PodcastsViewPresentation.continueListening(items, excluding: []) == items)
  }
}
