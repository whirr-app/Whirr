import AppModel
import DesignSystem
import Persistence
import SwiftUI
import SyncEngine
import TestSupport
import Testing
import UIKit

@testable import Whirr

@MainActor
@Suite("Continue Listening episode menu", .timeLimit(.minutes(1)))
struct HomeEpisodeMenuTests {
  @Test("Finishing two downloaded episodes in one show follows the visible episode")
  func finishSuccessiveEpisodes() async throws {
    let database = try AppDatabase.inMemory()
    let feedID = try await RSSFeedStore(database: database).subscribe(
      feedURL: URL(string: "https://example.test/show.xml")!, title: "Show", author: nil,
      synopsis: nil, artworkURL: nil, subscribedAt: Date())
    let episodes = RSSEpisodeStore(database: database)
    let states = RSSEpisodeStateStore(database: database)
    let keys = ["earlier", "latest"]
    _ = try await episodes.applyRefresh(
      feedId: feedID,
      episodes: keys.map { key in
        RSSEpisodeUpsert(
          identityKey: key, title: key, enclosureURL: URL(string: "https://example.test/\(key).mp3")!,
          durationSeconds: 2_760)
      })
    let ids = try await episodes.fetchEpisodeIDs(feedId: feedID, identityKeys: keys)
    for (index, key) in keys.enumerated() {
      _ = try await states.recordTick(
        episodeId: try #require(ids[key]), position: 60, finished: false, capturedSequence: 0,
        now: Date(timeIntervalSince1970: Double(100 + index)))
    }

    let session = UIHarnessSession()
    let backend = RSSEpisodeProgressBackend(
      episodeStore: episodes, stateStore: states, downloadPreferences: NoOpDownloadPreferences(),
      requestFinishedDownloadDeletion: { _, _ in })
    let intents = PlaybackPodcastEpisodeIntents(
      playback: session.playback, queue: NoOpListeningQueueStore(),
      downloadIntents: NoOpDownloadIntents(), progress: backend, savedShelf: NoOpSavedShelfStore())
    let downloads = FakeDownloadReading()
    let downloadStatus = DownloadStatusStore(downloadReading: downloads)
    let itemID = try #require(PodcastSourceIdentity.rss(feedId: feedID)).itemId
    downloads.pushEpisodePresence(
      Dictionary(
        uniqueKeysWithValues: keys.map {
          (EpisodeDownloadKey(itemID: itemID, episodeID: $0), ItemDownloadPresence.completed)
        }))
    let actions = ItemActionsModel(
      downloadStatus: downloadStatus, downloadIntents: NoOpDownloadIntents(),
      progressIntents: NoOpItemProgressIntents(), extrasAccess: NoOpItemDetailExtrasAccess(),
      episodeIntents: intents)
    let archive = EpisodeArchiveModel(store: EpisodeArchiveStore(database: database))
    let observation = Task { await archive.observe() }
    defer { observation.cancel() }
    try #require(
      await waitUntil("archive and downloads ready") {
        archive.loaded && actions.isDownloadComplete(itemID: itemID, episodeID: "latest")
      })

    let context = HomeShelfCardContext(
      coverClient: session.coverClient, playback: session.playback, actions: actions,
      washProvider: HomeWashProvider(
        service: session.paletteService, displaySize: HomeView.cardCoverSize, displayScale: 2),
      opensContinueCardImmediately: false, itemCardPlacement: .homeItemCard,
      callbacks: HomeShelfCardActions(
        onSelectItem: { _ in }, onPresentReader: { _, _, _ in }, onResumeListening: { _, _ in },
        onSelectDownloadedPodcast: { _ in }, onSelectEpisode: { _, _ in }, onSearch: { _ in }))
    let prefetch = HomeArtworkPrefetchController()
    func shelf(_ items: [HomeItem]) -> some View {
      let rail = HomeShelfView(
        section: .init(kind: .continueListening, title: "Continue Listening", content: .items(items)),
        selectedFilter: .all, context: context, artworkPrefetchController: prefetch,
        displayScale: 2, reduceMotion: true, onOpenSection: { _ in })
      // Keep the same show slot across updates, as the shelf's ForEach does.
      return ForEach(items) { item in
        rail.itemCard(
          item,
          layout: .resolve(horizontalSizeClass: .compact, availableWidth: 390, isAccessibilitySize: false),
          mixesSources: false)
      }
      .environment(\.episodeArchive, archive)
    }

    let reading = RSSContinueListeningReading(database: database)
    var rows = reading.observeContinueListening(limit: 10).makeAsyncIterator()
    var items = try #require(await rows.next())
    try await withKeyWindow(bounds: CGRect(x: 0, y: 0, width: 390, height: 844)) { scope in
      let host = scope.host(shelf(items))
      for key in keys.reversed() {
        try #require(items.map(\.episodeID) == [key])
        host.rootView = shelf(items)
        host.view.layoutIfNeeded()
        let id = try #require(ids[key])
        var finish: UIAction?
        try #require(
          await waitUntil("native episode menu for \(key)") {
            host.view.layoutIfNeeded()
            finish = finishAction(in: host.view)
            return finish != nil
          })
        let control = UIControl()
        control.addAction(try #require(finish), for: .touchUpInside)
        control.sendActions(for: .touchUpInside)
        try #require(
          await waitUntil("finished \(key)") {
            (try? await states.fetchState(episodeId: id))?.finished == true
          })
        items = try #require(await rows.next())
      }
      #expect(items.isEmpty)
    }
  }

  /// Use the action retained by SwiftUI. Reconstructing the menu from a fresh subject would
  /// always send the right ID and miss a stale action on the second episode. UIKit exposes
  /// the provider only at construction, so the lookup stays in the hosted test target.
  private func finishAction(in view: UIView) -> UIAction? {
    for case let interaction as UIContextMenuInteraction in view.interactions {
      let point = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
      guard
        let config = interaction.delegate?.contextMenuInteraction(
          interaction, configurationForMenuAtLocation: point),
        config.responds(to: NSSelectorFromString("actionProvider"))
          || config.responds(to: NSSelectorFromString("_actionProvider"))
          || class_getInstanceVariable(type(of: config), "_actionProvider") != nil,
        let block = config.value(forKey: "actionProvider")
      else { continue }
      typealias Provider = @convention(block) (NSArray) -> UIMenu?
      let provider = unsafeBitCast(block as AnyObject, to: Provider.self)
      guard let menu = provider([]) else { continue }
      let actions = leaves(menu)
      guard actions.contains(where: { $0.title == "Archive" }),
        actions.contains(where: { $0.title == "Remove Download" })
      else { continue }
      if let finish = actions.first(where: { $0.title == "Mark as Finished" }) { return finish }
    }
    for child in view.subviews {
      if let finish = finishAction(in: child) { return finish }
    }
    return nil
  }

  private func leaves(_ menu: UIMenu) -> [UIAction] {
    menu.children.flatMap { child -> [UIAction] in
      if let menu = child as? UIMenu { return leaves(menu) }
      if let action = child as? UIAction { return [action] }
      return []
    }
  }
}
