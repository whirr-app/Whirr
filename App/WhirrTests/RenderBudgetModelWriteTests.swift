import AppModel
import DesignSystem
import Foundation
import Persistence
import SwiftUI
import SyncEngine
import TestSupport
import Testing
import UIKit

@testable import Whirr

/// Model writes that are not playback ticks, each of which once rebuilt a whole scrolling page:
/// a download's state edge on a show's episode list or a smart list, an RSS transfer step on
/// Downloads, and a Listening Stats publish on Home in either mode.
@MainActor
@Suite("Render budget: model writes", .serialized, .timeLimit(.minutes(1)))
struct RenderBudgetModelWriteTests {
  /// The changed row and the two the list lays out below it, each once or twice: measured 3 and 6
  /// with this suite running first in both runs, so the second pass depends on whether the new list
  /// lands in one layout pass or two, not on suite order or leaked state. The budget allows a third
  /// pass. Independent of the show's length: before rows compared equal, all 60 ran twice.
  static let stateChangeRowBudget = 9

  /// A download's state change (queued, downloading, completed) re-emits the show's whole episode
  /// list, because the list selects the download state; it arrives several times per download.
  /// Only the changed row, and the rows the list lays out beside it, may re-run.
  @Test func aDownloadStateChangeRebuildsOnlyItsRow() async throws {
    let reading = ScriptedPodcastReading()
    let session = UIHarnessSession(manualTicks: true)
    let probe = RenderProbe()
    let page = NavigationStack {
      PodcastShowView(
        itemID: HarnessPodcastFixtures.showID, library: HarnessPodcastLibraryReading(),
        nativePodcastShowsReading: NoOpNativePodcastShowsReading(),
        coverClient: session.coverClient, paletteService: session.paletteService,
        playback: session.playback,
        makeModel: {
          PodcastShowModel(
            itemID: HarnessPodcastFixtures.showID, reading: reading,
            refreshing: HarnessPodcastRefreshing(scenario: .downloadTicking))
        },
        onSearch: { _ in }, onPresentEpisode: { _ in }, onOpenShowSettings: { _ in },
        refreshOnAppear: false)
    }
    .environment(\.renderProbe, probe)
    .environment(\.timeSaved, session.timeSaved)

    await withKeyWindow(bounds: RenderBudget.phoneBounds) { scope in
      let host = scope.host(page)
      reading.send(ScriptedPodcastReading.episodes(changingStatus: .queued))
      await settle(host, probe: probe)
      let mounted = probe.runs(of: "PodcastShowEpisodeRow")
      #expect(mounted > 2, "only \(mounted) rows rendered: the fixture cannot tell one row from all")

      probe.reset()
      reading.send(ScriptedPodcastReading.episodes(changingStatus: .downloading(progressFraction: 0)))
      await settle(host, probe: probe)
      let rebuilt = probe.runs(of: "PodcastShowEpisodeRow")
      #expect(rebuilt >= 1, "the changed row never redrew: the new list did not reach the page")
      #expect(
        rebuilt <= Self.stateChangeRowBudget,
        "\(rebuilt) rows rebuilt for one episode's download state")
    }
  }

  /// A new Listening Stats summary redraws the card, not the podcasts-only page around it.
  @Test func aStatsPublishRedrawsOnlyThePodcastsCard() async {
    await expectStatsPublishRedrawsOnlyTheCard(page: "PodcastsView") { session, model in
      HarnessPodcastsScreen(session: session, listeningStats: model)
    }
  }

  /// The same on full Home, where the summary also reached the page through its section list.
  @Test func aStatsPublishRedrawsOnlyHomesCard() async {
    await expectStatsPublishRedrawsOnlyTheCard(page: "HomeView") { session, model in
      HarnessHomeScreen(session: session, listeningStats: model)
    }
  }

  /// An RSS transfer replaces the feeds at every 2% step. Only the moving feed's row redraws,
  /// not the Downloads page or the other feeds.
  @Test func anRSSTransferStepRedrawsOnlyItsFeed() async {
    let session = UIHarnessSession(manualTicks: true)
    let probe = RenderProbe()
    let reading = ScriptedRSSDownloadsReading()
    let page = NavigationStack {
      DownloadsView(
        makeHomeModel: {
          HomeMoreModel(
            section: .downloaded, filter: .all, home: session.homeReading, sync: session.homeSync,
            storageReading: session.storageReading)
        },
        makePodcastShowModel: { itemID, filter in
          PodcastShowModel(
            itemID: itemID, reading: HarnessPodcastReading(scenario: UIHarness.podcastScenario),
            episodeIntents: NoOpPodcastEpisodeIntents(), initialFilter: filter)
        },
        storageReading: session.storageReading, rssDownloadsReading: reading,
        nativeSubscriptionsEnabled: true, downloadIntents: session.downloadIntents,
        downloadStatus: session.downloadStatus, downloadActivity: session.downloadActivity,
        coverClient: session.coverClient, paletteService: session.paletteService,
        playback: session.playback, actions: session.actions,
        onSelectItem: { _ in }, onPresentReader: { _, _, _ in }, onSearch: { _ in })
    }
    .environment(\.renderProbe, probe)

    await withKeyWindow(bounds: Self.wholePageBounds) { scope in
      let host = scope.host(page)
      reading.send(ScriptedRSSDownloadsReading.feeds(transferredBytes: 10))
      await settle(host, probe: probe)
      let mounted = probe.runs(of: "DownloadedFeedRow")
      #expect(mounted >= ScriptedRSSDownloadsReading.feedCount, "only \(mounted) feed rows rendered")
      // Until the rows' comparison goes live, a fraction of a second after mount, every step redraws
      // every row without calling `==` (`awaitEquatableComparisonLive`). The row type is private to
      // its screen, so unmeasured steps stand in for a sentinel.
      var comparesRows = false
      for bytes in Int64(11)...40 where comparesRows == false {
        probe.reset()
        reading.send(ScriptedRSSDownloadsReading.feeds(transferredBytes: bytes))
        await settle(host, probe: probe)
        comparesRows = probe.runs(of: "DownloadedFeedRow") < ScriptedRSSDownloadsReading.feedCount
      }
      #expect(
        comparesRows,
        "every step redrew every feed row: their comparison never went live, or each row really redraws")

      probe.reset()
      reading.send(ScriptedRSSDownloadsReading.feeds(transferredBytes: 50))
      await settle(host, probe: probe)
      #expect(probe.runs(of: "DownloadsView") == 0, "the page rebuilt for a transfer step")
      let rebuilt = probe.runs(of: "DownloadedFeedRow")
      #expect(rebuilt >= 1, "the moving feed never redrew: the step did not reach its row")
      #expect(rebuilt <= 2, "\(rebuilt) feed rows rebuilt for one feed's transfer step")
    }
  }

  /// Downloading from a smart list changes one episode's download presence at each edge. The
  /// screen's menus ask which episodes are downloadable; only those controls may hear of it, not
  /// the screen and every row with it.
  @Test func aPresenceEdgeOnASmartListRedrawsNoRows() async throws {
    let session = UIHarnessSession(manualTicks: true)
    let probe = RenderProbe()
    let fixture = try await SmartListScreenFixture.make(episodes: 20)
    let downloads = FakeDownloadReading()
    let downloadStatus = DownloadStatusStore(downloadReading: downloads)
    downloads.pushPresence([:])
    downloads.pushAudioPresence([:])
    downloads.pushEpisodePresence([:])
    let page = NavigationStack {
      SmartListView(
        listID: fixture.listID,
        access: SmartListsAccess(
          services: fixture.services, playback: SmartListPlaybackAdapter(playback: session.playback)),
        coverClient: session.coverClient, paletteService: session.paletteService,
        downloadStatus: downloadStatus, playback: session.playback, actions: session.actions,
        onSelectEpisode: { _, _, _ in }, onOpenShow: { _ in }, onSearch: { _ in })
    }
    .environment(\.renderProbe, probe)

    try await withKeyWindow(bounds: RenderBudget.phoneBounds) { scope in
      let host = scope.host(page)
      await settle(host, probe: probe, until: { probe.runs(of: "PodcastEpisodeCardWithMenu") > 2 })
      let mounted = probe.runs(of: "PodcastEpisodeCardWithMenu")
      #expect(mounted > 2, "only \(mounted) rows rendered: the fixture cannot tell one row from all")

      probe.reset()
      downloads.pushEpisodePresence([fixture.firstEpisodeKey: .partial])
      // Positive control: without it, an edge that never reached the page would pass the zero
      // counts below.
      let key = fixture.firstEpisodeKey
      let delivered = await waitUntil("the presence edge reaches the status store") {
        downloadStatus.presence(for: key.itemID, episodeID: key.episodeID) == .partial
      }
      try #require(delivered)
      await settle(host, probe: probe)
      #expect(probe.runs(of: "SmartListView") == 0, "the screen rebuilt for one episode's download")
      #expect(probe.runs(of: "PodcastEpisodeCardWithMenu") == 0, "rows rebuilt for one episode's download")
    }
  }

  /// A progress tick redraws the download bubble's ring, never the menu around it: a menu rebuilt
  /// under the finger loses the tap on its Pause.
  @Test func aDownloadTickRedrawsTheRingNotItsMenu() async {
    let reading = ScriptedItemDownloadReading()
    let model = ItemDownloadModel(
      itemID: "item", downloadReading: reading, downloadIntents: NoOpDownloadIntents())
    let probe = RenderProbe()
    let page = NavigationStack {
      Color.clear.toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          ItemDetailDownloadBubbleView(model: model, category: .audiobook, hasReadableEbook: false)
        }
      }
    }
    .environment(\.renderProbe, probe)
    let menu = "ItemDetailDownloadBubbleMenu"
    let label = "ItemDetailDownloadBubbleMenuLabel"

    await withKeyWindow(bounds: RenderBudget.phoneBounds) { scope in
      let host = scope.host(page)
      func advance(to percent: Int) async {
        let fraction = Double(percent) / 100
        reading.send(fraction)
        await waitUntil("the tick reaches the model") { @MainActor in
          model.status == .downloading(progressFraction: fraction)
            && model.formatStatus.audio == .downloading(progressFraction: fraction)
        }
        await settle(host, probe: probe)
      }
      await advance(to: 1)
      await settle(host, probe: probe, until: { probe.runs(of: menu) > 0 })
      // Until the comparison goes live, a fraction of a second after mount, `.equatable()` reports
      // a change without calling `==` (`awaitEquatableComparisonLive`).
      var holds = false
      for percent in 2...40 where holds == false {
        probe.reset()
        await advance(to: percent)
        holds = probe.runs(of: menu) == 0 && probe.runs(of: label) > 0
      }
      #expect(holds, "every tick rebuilt the menu, or no tick reached its label")

      probe.reset()
      for percent in 41...45 { await advance(to: percent) }
      #expect(probe.runs(of: menu) == 0, "a progress tick rebuilt the menu")
      #expect(probe.runs(of: label) >= 1, "the ring never redrew")
    }
  }

  /// Tall enough that the card, below every shelf on Home, is laid out rather than left lazy.
  private static let wholePageBounds = CGRect(x: 0, y: 0, width: 393, height: 6_000)

  private func expectStatsPublishRedrawsOnlyTheCard<Page: View>(
    page name: String, @ViewBuilder page: (UIHarnessSession, ListeningStatsModel) -> Page
  ) async {
    let session = UIHarnessSession(manualTicks: true)
    let probe = RenderProbe()
    let first = UIHarnessFixtures.listeningStats(now: UIHarnessFixtures.homeNow)
    let provider = ScriptedListeningStatsProviding(snapshot: first)
    let model = ListeningStatsModel(stats: provider)
    let root = page(session, model)
      .environment(\.renderProbe, probe)
      .environment(\.timeSaved, session.timeSaved)

    await withKeyWindow(bounds: Self.wholePageBounds) { scope in
      let host = scope.host(root)
      await settle(host, probe: probe)
      #expect(probe.rendered.contains(name))
      #expect(probe.rendered.contains("HomeListeningStatsSection"), "the card never rendered")

      probe.reset()
      provider.snapshot = ListeningStatsSnapshot(
        fetchedAt: first.fetchedAt, totalSeconds: first.totalSeconds + 3_600, days: first.days,
        weekdaySeconds: first.weekdaySeconds, titles: first.titles)
      await model.republish()
      await settle(host, probe: probe)
      #expect(probe.runs(of: "HomeListeningStatsSection") >= 1, "the new summary never reached the card")
      #expect(probe.runs(of: name) == 0, "the page rebuilt for a stats publish")
    }
  }

  private func settle(
    _ host: UIViewController, probe: RenderProbe, until loaded: () -> Bool = { true }
  ) async {
    await awaitQuiescence("page settles", stableFor: 100) {
      await Task.yield()
      host.view.setNeedsLayout()
      host.view.layoutIfNeeded()
      // A database-backed page reports nothing new while its first read is in flight.
      guard loaded() else { return UUID().uuidString }
      return probe.counts.sorted { $0.key < $1.key }.description
    }
  }
}

/// A show reader whose episode list the case emits by hand.
private struct ScriptedPodcastReading: PodcastReading {
  private let stream: AsyncStream<[PodcastEpisodeSummary]>
  private let continuation: AsyncStream<[PodcastEpisodeSummary]>.Continuation

  init() {
    (stream, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
  }

  func send(_ episodes: [PodcastEpisodeSummary]) { continuation.yield(episodes) }

  func observeEpisodes(itemId: String) -> AsyncStream<[PodcastEpisodeSummary]> { stream }

  func observeShowDiagnostics(itemId: String) -> AsyncStream<PodcastShowDiagnostics?> {
    AsyncStream { $0.yield(nil) }
  }

  func episode(itemID: String, episodeID: String) async throws -> PodcastEpisodeContext? { nil }

  static let changingEpisodeID = "state-changing"

  /// Sixty episodes, newest first; the newest, at the top of the page, carries `status`.
  static func episodes(changingStatus status: ItemDownloadStatus) -> [PodcastEpisodeSummary] {
    (0..<60).map { index in episode(index, status: index == 0 ? status : .notDownloaded) }
  }

  private static func episode(_ index: Int, status: ItemDownloadStatus) -> PodcastEpisodeSummary {
    let id = index == 0 ? changingEpisodeID : "steady-\(index)"
    let publishedAt = HarnessPodcastFixtures.now.addingTimeInterval(-86_400 * Double(index))
    return HarnessPodcastFixtures.episode(
      id: id, title: "Episode \(60 - index): Notes from the shipping lanes",
      subtitle: "Buoy telemetry, weather routing, and the people who listen to the sea",
      duration: 2_700, publishedAt: publishedAt, status: status, available: true)
  }
}

/// An RSS downloads reader whose feeds the case emits by hand.
private struct ScriptedRSSDownloadsReading: RSSDownloadsReading {
  private let stream: AsyncStream<[RSSDownloadedFeed]>
  private let continuation: AsyncStream<[RSSDownloadedFeed]>.Continuation

  init() {
    (stream, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
  }

  func send(_ feeds: [RSSDownloadedFeed]) { continuation.yield(feeds) }

  func observeRSSDownloads() -> AsyncStream<[RSSDownloadedFeed]> { stream }

  static let feedCount = 8

  /// Eight feeds with a completed episode each; the first also has one in flight at `transferredBytes`.
  static func feeds(transferredBytes: Int64) -> [RSSDownloadedFeed] {
    (0..<Int64(feedCount)).map { id in
      var episodes = [
        RSSDownloadedEpisode(
          id: "done-\(id)", title: "Episode \(id)", state: .completed, actualBytes: 1_000,
          expectedBytes: 1_000, holdReason: nil)
      ]
      if id == 0 {
        episodes.insert(
          RSSDownloadedEpisode(
            id: "moving", title: "In flight", state: .downloading, actualBytes: transferredBytes,
            expectedBytes: 100, holdReason: nil), at: 0)
      }
      return RSSDownloadedFeed(
        id: id, title: "Feed \(id)", author: "Host \(id)",
        sourceURL: URL(string: "https://example.test/\(id).xml")!, episodes: episodes)
    }
  }
}

/// A smart list over a real in-memory database: one subscribed device feed, every episode
/// matching the default rules.
private struct SmartListScreenFixture {
  enum FixtureError: Error { case noRowID }

  let services: SmartListServices
  let listID: Int64
  let firstEpisodeKey: EpisodeDownloadKey

  static func make(episodes count: Int) async throws -> Self {
    let database = try AppDatabase.inMemory()
    let defaults = FakeNativePodcastSubscriptionsDefaults()
    defaults.setBoolValue(true, forKey: NativePodcastSubscriptionsPreference.storageKey)
    let services = SmartListServices(
      database: database,
      subscriptions: NativePodcastSubscriptionsPreference(defaults: defaults),
      accountIdentity: DefaultAccountIdentityReading(database: database), now: { Date() })
    let feedID = try await database.writeAsync { db -> Int64 in
      var feed = RSSFeedRecord(
        feedURL: "https://example.test/feed.xml", title: "Shipping Lanes", subscribedAt: .now,
        refreshGeneration: 1)
      try feed.insert(db)
      guard let feedID = feed.id else { throw FixtureError.noRowID }
      for index in 0..<count {
        var episode = RSSEpisodeRecord(
          feedId: feedID, identityKey: "e\(index)", title: "Episode \(count - index)",
          enclosureURL: "https://audio.example/e\(index).mp3",
          publishedAt: Date.now.addingTimeInterval(-3_600 * Double(index)), durationSeconds: 1_800,
          lastSeenGeneration: 1)
        try episode.insert(db)
      }
      return feedID
    }
    let list = try await services.store.create(name: "Commute")
    return Self(
      services: services, listID: list.id,
      firstEpisodeKey: EpisodeDownloadKey(itemID: "rss:\(feedID)", episodeID: "e0"))
  }
}

/// A stats provider whose cached snapshot the case replaces by hand.
private final class ScriptedListeningStatsProviding: ListeningStatsProviding, @unchecked Sendable {
  private let lock = NSLock()
  private var stored: ListeningStatsSnapshot

  init(snapshot: ListeningStatsSnapshot) { stored = snapshot }

  var snapshot: ListeningStatsSnapshot {
    get { lock.withLock { stored } }
    set { lock.withLock { stored = newValue } }
  }

  func cachedListeningStats() async -> ListeningStatsSnapshot? { snapshot }

  func refreshListeningStats(
    trigger: ListeningStatsRefreshTrigger, beforeFetch: @escaping @concurrent @Sendable () async -> Void
  ) async -> Bool { true }
}

/// One item's download, advancing only when the case says so, in both its status projections.
private struct ScriptedItemDownloadReading: DownloadReading {
  private let base = NoOpDownloadReading()
  private let statuses = AsyncStream.makeStream(of: ItemDownloadStatus.self)
  private let formats = AsyncStream.makeStream(of: ItemFormatDownloadStatus.self)

  func send(_ fraction: Double) {
    statuses.continuation.yield(.downloading(progressFraction: fraction))
    formats.continuation.yield(
      ItemFormatDownloadStatus(audio: .downloading(progressFraction: fraction)))
  }

  func currentItemDownloadStatus(itemId: String) -> ItemDownloadStatus {
    .downloading(progressFraction: 0)
  }

  func currentItemDownloadStatusAsync(itemId: String) async -> ItemDownloadStatus {
    currentItemDownloadStatus(itemId: itemId)
  }

  func observeItemDownloadStatus(itemId: String) -> AsyncStream<ItemDownloadStatus> {
    statuses.stream
  }

  func currentItemFormatDownloadStatus(itemId: String) -> ItemFormatDownloadStatus {
    ItemFormatDownloadStatus(audio: .downloading(progressFraction: 0))
  }

  func currentItemFormatDownloadStatusAsync(itemId: String) async -> ItemFormatDownloadStatus {
    currentItemFormatDownloadStatus(itemId: itemId)
  }

  func observeItemFormatDownloadStatus(itemId: String) -> AsyncStream<ItemFormatDownloadStatus> {
    formats.stream
  }

  func observeItemDownloadAggregate(itemId: String) -> AsyncStream<DownloadAggregate> {
    base.observeItemDownloadAggregate(itemId: itemId)
  }

  func observeItemDownloadPresence() -> AsyncStream<[String: ItemDownloadPresence]> {
    base.observeItemDownloadPresence()
  }

  func observeItemAudioDownloadPresence() -> AsyncStream<[String: ItemDownloadPresence]> {
    base.observeItemAudioDownloadPresence()
  }

  func observeEpisodeDownloadPresence() -> AsyncStream<[EpisodeDownloadKey: ItemDownloadPresence]> {
    base.observeEpisodeDownloadPresence()
  }
}
