import AppModel
import DesignSystem
import Foundation
import Persistence
import PlayerCore
import SwiftUI
import SyncEngine
import Testing

@testable import Whirr

/// Screens may not rebuild on every playback tick.
/// Each case plays a title at 1.5× with a sleep timer counting down, shows the screen that carries
/// that title, steps the window, and checks each probed view against its budget. Where a screen
/// shows a position for the playing title, the view that prints it is a list-cadence control: it
/// re-runs once in the window only if the playing title is on the screen, so a case playing a title
/// the screen never shows cannot pass. Screens whose rows read no position say so.
@MainActor
@Suite("Render budget: screens", .serialized, .timeLimit(.minutes(1)))
struct RenderBudgetScreenTests {
  /// Home with the Listening Stats card, which reads time saved (`0ace452ac`), and the playing
  /// title on the Continue shelf.
  @Test func home() async throws {
    let run = try #require(await RenderBudgetRun.playing(itemID: RenderBudgetTitles.homeContinue))
    await run.measure(
      HarnessHomeScreen(session: run.session, listeningStats: UIHarness.makeListeningStatsModel()),
      expectsProbes: [
        "HomeView", "HomeListeningStatsSection", "HomeItemShelfCard", "HomePodcastEpisodeShelfCard",
        "HomeSavedShelfCard",
      ])
    expectRenderBudget(
      run.probe, screens: ["HomeView", "HomeListeningStatsSection"],
      menuSources: ["HomeItemShelfCard", "HomePodcastEpisodeShelfCard", "HomeSavedShelfCard"],
      listCadenceControls: ["DisplayedPositionReader"])
  }

  /// Podcasts-only Home, whose Listening Stats card reads time saved the same way.
  @Test func podcastsOnlyHome() async throws {
    let run = try #require(
      await RenderBudgetRun.playing(
        itemID: RenderBudgetTitles.homeEpisodeShow, episodeID: RenderBudgetTitles.homeEpisode))
    await run.measure(
      HarnessPodcastsScreen(session: run.session, listeningStats: UIHarness.makeListeningStatsModel()),
      expectsProbes: [
        "PodcastsView", "HomeListeningStatsSection", "HomeItemShelfCard", "PodcastEpisodeCardWithMenu",
      ])
    expectRenderBudget(
      run.probe, screens: ["HomeListeningStatsSection"],
      menuSources: [
        "PodcastsView", "HomeItemShelfCard", "PodcastEpisodeCardWithMenu",
      ],
      listCadenceControls: ["WideCompactCard"])
  }

  /// The Stats screen reads time saved for its headline figures.
  @Test func listeningStats() async throws {
    let run = try #require(await RenderBudgetRun.playing())
    let model = UIHarness.makeListeningStatsModel()
    await model.refresh(trigger: .appearance)
    await run.measure(
      NavigationStack {
        ListeningStatsView(
          model: model, nativePodcastsEnabled: false, coverClient: run.session.coverClient,
          catalogued: { _ in nil }, onSelectItem: { _ in })
      },
      expectsProbes: ["ListeningStatsView"])
    expectRenderBudget(run.probe, screens: ["ListeningStatsView"])
  }

  /// The playing title's own page. Its Chapters section lives in a sheet with its own case.
  @Test func itemDetail() async throws {
    let run = try #require(await RenderBudgetRun.playing(itemID: UIHarness.detailItemID))
    await run.measure(
      NavigationStack { HarnessItemDetailView(session: run.session) },
      expectsProbes: ["ItemDetailView", "ItemDetailDownloadBubbleView"])
    expectRenderBudget(
      run.probe,
      menuSources: ["ItemDetailView", "ItemDetailDownloadBubbleView"],
      listCadenceControls: ["ItemDetailPlaybackButton"])
  }

  /// Library rows read no playback position at all, so the playing title has nothing live here: a
  /// regression guard with no control. Downloads and Search rows are the same.
  @Test func library() async throws {
    let run = try #require(await RenderBudgetRun.playing())
    await run.measure(
      HarnessLibraryScreen(session: run.session),
      expectsProbes: [
        "LibraryBrowseRootView", "BrowseFilterMenu", "LibraryBrowseTitleInteractionModifier",
        "FilterButton",
      ])
    expectRenderBudget(
      run.probe,
      menuSources: [
        "LibraryBrowseRootView", "BrowseFilterMenu",
        "LibraryBrowseTitleInteractionModifier", "FilterButton",
      ])
  }

  @Test func downloads() async throws {
    let run = try #require(await RenderBudgetRun.playing())
    await run.measure(
      NavigationStack { HarnessDownloadsScreen(session: run.session) },
      expectsProbes: ["DownloadsView", "DownloadRowMenuModifier"])
    expectRenderBudget(
      run.probe, screens: ["DownloadsView"],
      menuSources: ["DownloadRowMenuModifier"])
  }

  @Test func search() async throws {
    let run = try #require(await RenderBudgetRun.playing(itemID: UIHarnessFixtures.mixedItemID))
    await run.measure(
      HarnessSearchScreen(session: run.session),
      expectsProbes: [
        "SearchView", "SearchResultsList", "SearchItemContextMenuModifier", "SearchIdleView",
      ])
    expectRenderBudget(
      run.probe, screens: ["SearchView"],
      menuSources: ["SearchResultsList", "SearchItemContextMenuModifier", "SearchIdleView"])
  }

  /// A podcast show's page while one of its episodes plays: that episode's row reads the list
  /// position, the control proving the playing title is on the page. The show's Continue slot
  /// stays empty while the show starts or plays, so the playing episode's row appears once.
  @Test func podcastShow() async throws {
    try #require(
      await awaitEquatableComparisonLive(
        of: "PodcastEpisodeRowActionMenu", RenderBudgetSentinels.podcastEpisodeRow))
    let run = try #require(
      await RenderBudgetRun.playing(
        itemID: HarnessPodcastFixtures.showID, episodeID: RenderBudgetTitles.showEpisode))
    await run.measure(
      NavigationStack {
        PodcastShowView(
          itemID: HarnessPodcastFixtures.showID, library: HarnessPodcastLibraryReading(),
          nativePodcastShowsReading: NoOpNativePodcastShowsReading(),
          coverClient: run.session.coverClient, paletteService: run.session.paletteService,
          playback: run.session.playback,
          makeModel: {
            PodcastShowModel(
              itemID: HarnessPodcastFixtures.showID,
              reading: HarnessPodcastReading(scenario: .offline),
              refreshing: HarnessPodcastRefreshing(scenario: .offline))
          },
          onSearch: { _ in }, onPresentEpisode: { _ in }, onOpenShowSettings: { _ in },
          refreshOnAppear: false)
      },
      expectsProbes: ["PodcastShowView", "PodcastEpisodeRowActionMenu"])
    #expect(run.probe.runs(of: "PodcastShowContinueEyebrow") == 0)
    expectRenderBudget(
      run.probe,
      menuSources: [
        "PodcastShowView", "PodcastEpisodeRowActionMenu",
      ],
      listCadenceControls: ["PodcastShowEpisodeRow"])
  }

  // MARK: - Sheets

  /// The item page's chapters sheet: its section highlights the playing chapter (`5b78a9099`)
  /// through a reader, so the list rebuilds once a chapter, not per tick.
  @Test func itemDetailChaptersSheet() async throws {
    let run = try #require(await RenderBudgetRun.playing())
    let item = try #require(await RenderBudgetItems.summary(UIHarnessFixtures.itemID))
    let extras = ItemDetailExtrasModel(itemId: item.serverItemId, access: run.session.extrasAccess)
    await run.measure(
      NavigationStack {
        ItemDetailChaptersSheet(
          item: item, extrasModel: extras, playback: run.session.playback,
          contentsModel: ItemContentsModel(
            itemId: item.serverItemId, readerReading: run.session.readerStateReading,
            tableOfContents: run.session.readerTableOfContents),
          isFinished: false, onSelectChapter: { _ in }, onPresentReaderAtEntry: { _, _, _, _ in })
      },
      expectsProbes: ["ItemDetailChaptersSection", "ChapterSelectorList", "ChapterRow"])
    expectRenderBudget(
      run.probe, screens: ["ItemDetailChaptersSection", "ChapterRow"], menuSources: ["ChapterSelectorList"],
      listCadenceControls: ["ChapterRow"])
  }

  @Test func playerChaptersSheet() async throws {
    let run = try #require(await RenderBudgetRun.playing())
    await run.measure(
      PlayerChaptersSheet(
        itemID: UIHarnessFixtures.itemID, episodeID: nil, player: run.session.player,
        playback: run.session.playback, finishedStatus: run.session.finishedStatus,
        fallbackChapterMap: nil, actions: run.session.actions, isPresented: .constant(true)),
      expectsProbes: ["PlayerChaptersSheet", "ChapterSelectorList", "ChapterRow"])
    expectRenderBudget(
      run.probe, screens: ["PlayerChaptersSheet", "ChapterRow"], menuSources: ["ChapterSelectorList"],
      listCadenceControls: ["ChapterRow"])
  }

  @Test func playerHistorySheet() async throws {
    let run = try #require(await RenderBudgetRun.playing())
    let history = ItemHistoryModel(
      itemId: UIHarnessFixtures.itemID, category: .audiobook, history: run.session.historyAccess)
    let chapters = run.session.player.state.item?.chapters
    await run.measure(
      PlayerHistorySheet(
        historyModel: history,
        makeBook: { ItemDetailHistoryBook(chapterMap: chapters, durationSeconds: nil) },
        itemID: UIHarnessFixtures.itemID, playback: run.session.playback,
        isPresented: .constant(true)),
      expectsProbes: ["PlayerHistorySheet"])
    expectRenderBudget(run.probe, screens: ["PlayerHistorySheet"])
  }

  /// Up Next's live leaf is the now-playing card's time left, but the harness never publishes a
  /// displayed bookmark, so the card is absent and the sheet has no control: a regression guard.
  @Test func upNextSheet() async throws {
    let run = try #require(await RenderBudgetRun.playing())
    let store = HarnessListeningQueueStore(count: 6)
    await run.measure(
      ListeningQueueSheet(
        model: ListeningQueueModel(reading: store, storing: store),
        coverClient: run.session.coverClient, playback: run.session.playback,
        onOpen: { _, _ in }, onDismiss: {}),
      expectsProbes: [
        "ListeningQueueSheet", "ListeningQueueRowView", "ListeningQueueHandOffLine",
      ])
    expectRenderBudget(
      run.probe,
      menuSources: [
        "ListeningQueueSheet", "ListeningQueueRowView", "ListeningQueueHandOffLine",
      ])
  }

  @Test func playerBookmarks() async throws {
    let run = try #require(await RenderBudgetRun.playing())
    await run.measure(
      PlayerBookmarksList(
        model: AudioBookmarksModel(itemID: UIHarnessFixtures.itemID, intents: NoOpAudioBookmarkIntents()),
        chapters: run.session.player.state.item?.chapters.chapters ?? [], onSelect: { _ in }),
      expectsProbes: ["PlayerBookmarksList"])
    expectRenderBudget(run.probe, menuSources: ["PlayerBookmarksList"])
  }
}

nonisolated enum RenderBudgetTitles {
  /// The audiobook on Home's Continue shelf fixture.
  static let homeContinue = "home-cl-audiobook"
  /// The cached episode of `HarnessPodcastFixtures.showID` in the offline scenario.
  static let showEpisode = "cached"
  /// The newest episode on the podcasts shelves (`UIHarnessFixtures.homePodcastEpisodes`).
  static let homeEpisodeShow = "home-podcast-show"
  static let homeEpisode = "home-episode-one"
}

/// Views that hold a gated view still while redrawing around it, for
/// `awaitEquatableComparisonLive`.
@MainActor
enum RenderBudgetSentinels {
  /// An episode row whose title follows `pass`; its ellipsis menu's inputs never change.
  static func podcastEpisodeRow(pass: Int) -> PodcastEpisodeRowView {
    PodcastEpisodeRowView(
      title: "Pass \(pass)", synopsis: nil, dateText: "", durationText: "", progressText: nil,
      playbackStatus: .inProgress, playbackStatusText: "", serverAvailability: .available,
      serverAvailabilityText: "",
      deviceStatus: PodcastEpisodeDeviceDownloadStatus(
        kind: .notDownloaded, text: "", systemImage: "arrow.down.circle"),
      downloadAction: nil, selectionAccessibilityHint: "",
      contextMenuAccessibilityLabel: "Episode actions", contextMenuAccessibilityHint: "",
      contextActionSections: [
        [MediaContextAction(id: "play", label: "Play", hint: "", systemImage: "play.fill")]
      ],
      onSelect: {}, onSelectAction: { _ in })
  }
}

@MainActor
enum RenderBudgetItems {
  /// The harness library's row for an item, as the shell would pass it to a sheet.
  static func summary(_ itemID: String) async -> ItemSummary? {
    for await summary in HarnessLibraryReading().observeItemDetail(itemId: itemID) {
      return summary
    }
    return nil
  }
}
