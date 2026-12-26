import AppModel
import Foundation
import Persistence
import SwiftUI
import SyncEngine
import TestSupport
import Testing

@testable import Whirr

/// The mini player's long-press menu, Mark as Finished and Close Player, over a real
/// `PlaybackModel`.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MiniPlayerMenuTests {

  /// `stop()` alone leaves the bar on the retained bookmark; Close must take it away. The UI
  /// harness session keeps no bookmark, so this drives a playback harness over a fake store that
  /// does, and the test fails if Close only stops.
  @Test func closePlayerStopsPlaybackAndTakesTheBarAway() async throws {
    let bookmarks = FakePlaybackBookmarkStoring()
    let harness = PlaybackModelHarness(bookmarkStore: bookmarks)
    let playback = harness.model
    await harness.startStreaming(Self.prepared)
    // A push before the model subscribes is dropped.
    await bookmarks.observationRecorder.waitUntil(count: 1)
    bookmarks.push(Self.bookmark)
    let isRetained = await awaitCondition(
      "the started item is retained as the bookmark",
      observing: {
        "displayed \(String(describing: playback.displayedItem?.serverItemId)), "
          + "active \(String(describing: playback.activeItemID)), "
          + "subscriptions \(bookmarks.observationRecorder.count)"
      },
      until: { playback.displayedItem == Self.bookmark })
    try #require(isRetained.isObserved)
    #expect(Self.isBarPresented(playback))

    Self.menu(playback, actions: nil).close()

    let isGone = await waitUntil("the bar goes after Close Player") {
      Self.isBarPresented(playback) == false
    }
    #expect(isGone)
    #expect(playback.activeItemID == nil)
    #expect(playback.displayedItem == nil)
    #expect(bookmarks.clearBookmarkCallCount == 1)
  }

  /// The bar's Mark as Finished is the full player's: playback stops before the finish write, so
  /// no progress tick can overwrite it, and the write carries the duration the bar was given.
  @Test func markAsFinishedStopsPlaybackAndFinishesTheTitleAtItsEnd() async throws {
    let harness = PlaybackModelHarness(bookmarkStore: FakePlaybackBookmarkStoring())
    let playback = harness.model
    await harness.startStreaming(Self.prepared)
    try #require(playback.activeItemID == "item-1")
    let progress = RecordingProgressIntents()
    let actions = ItemActionsModel(
      downloadStatus: DownloadStatusStore(downloadReading: NoOpDownloadReading()),
      downloadIntents: NoOpDownloadIntents(), progressIntents: progress,
      extrasAccess: NoOpItemDetailExtrasAccess(), episodeIntents: NoOpPodcastEpisodeIntents())

    Self.menu(playback, actions: actions).markAsFinished()

    let isFinished = await waitUntil("the finish write lands") {
      await progress.finished.isEmpty == false
    }
    #expect(isFinished)
    let finished = await progress.finished
    #expect(finished == [.init(itemID: "item-1", episodeID: nil, duration: 1_000)])
    #expect(playback.activeItemID == nil)
  }

  private static func menu(_ playback: PlaybackModel, actions: ItemActionsModel?) -> MiniPlayerMenu {
    MiniPlayerMenu(
      playback: playback, actions: actions, itemID: "item-1", episodeID: nil,
      finishDuration: 1_000)
  }

  private static let bookmark = PlaybackBookmark(
    serverItemId: "item-1", episodeID: nil, title: "Title", author: "Author",
    durationSeconds: 1_000, positionSeconds: 10, isFinished: false)

  private static var prepared: PreparedPlayback {
    PlaybackFixture.prepared(
      itemID: "item-1", episodeID: nil, startPosition: 10, duration: 1_000,
      tracks: [
        PlaybackFixture.track(
          index: 0, startOffset: 0, duration: 1_000,
          url: URL(string: "https://example.test/track.mp3")!, mimeType: "audio/mpeg",
          title: "Track 1")
      ],
      chapters: [], source: .streaming)
  }

  private static func isBarPresented(_ playback: PlaybackModel) -> Bool {
    MiniPlayerAccessoryPresentation.isPresented(
      nowPlayingIdentity: playback.nowPlayingIdentity, isSelecting: false)
  }
}

/// Records each finish write; every other intent succeeds and does nothing.
private actor RecordingProgressIntents: ItemProgressIntents {
  struct Finish: Equatable {
    let itemID: String
    let episodeID: String?
    let duration: Double?
  }

  private(set) var finished: [Finish] = []

  func markAsFinished(itemID: String, episodeID: String?, duration: Double?) async throws {
    finished.append(Finish(itemID: itemID, episodeID: episodeID, duration: duration))
  }

  func resetProgress(itemID: String, episodeID: String?) async throws {}
  func resetEbookProgress(itemID: String) async throws {}
  func setContinueListeningVisibility(
    itemID: String, episodeID: String?, isHidden: Bool
  ) async throws {}
  func setEpisodesFinished(
    itemID: String, episodes: [EpisodeProgressChange], isFinished: Bool
  ) async throws {}
}
