import Foundation
import Persistence
import PlayerCore
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

/// `close()`: the mini player's Close Player. Unlike `stop()`, it forgets the retained bookmark,
/// so nothing is left for the bar to fall back to.
extension PlaybackModelTests {

  @Test func closeStopsPlaybackAndForgetsTheRetainedItem() async {
    let (model, _, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    sync.stubStartSession(.success(Self.preparedPlayback(startPosition: 0)))
    await model.start(itemID: "item-1")
    let bookmark = Self.bookmark(itemID: "item-1")
    bookmarkStore.push(bookmark)
    await Self.waitForDisplayState(model) { $0.displayedItem == bookmark }
    let changes = ChangeCounter()
    Self.countIdentityWrites(of: model, into: changes)

    await model.close()

    #expect(changes.count == 1, "the bar goes in one step, never through another title")
    #expect(bookmarkStore.clearBookmarkCallCount == 1)
    #expect(model.activeItemID == nil)
    #expect(model.phase == .idle)
    #expect(model.displayedItem == nil)
    #expect(model.nowPlayingIdentity == nil)
    #expect(sync.calls.contains(.stopSession))
  }

  /// The listener asked for the bar to go: a failed delete must not keep playback running. The
  /// bookmark survives the failure, so the bar may come back at the next launch.
  @Test func closeStopsEvenWhenTheClearFails() async {
    let (model, _, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    sync.stubStartSession(.success(Self.preparedPlayback(startPosition: 0)))
    await model.start(itemID: "item-1")
    bookmarkStore.stubClearBookmark(throwing: PlaybackCoordinatorError.unknownItem("item-1"))

    await model.close()

    #expect(model.activeItemID == nil)
    #expect(model.nowPlayingIdentity == nil)
    #expect(sync.calls.contains(.stopSession))
  }

  /// `stop()` has no idle guard: from a retained-only bar it would still send the unkeyed close
  /// and its sync trigger.
  @Test func closingARetainedItemSendsNoStop() async {
    let (model, player, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    let bookmark = Self.bookmark(itemID: "item-1")
    bookmarkStore.push(bookmark)
    await Self.waitForDisplayState(model) { $0.displayedItem == bookmark }

    await model.close()

    #expect(model.displayedItem == nil)
    #expect(model.nowPlayingIdentity == nil)
    #expect(sync.calls.contains(.stopSession) == false)
    #expect(sync.calls.contains(.notifyImmediateSyncTrigger(.closing)) == false)
    #expect(player.intents.isEmpty)
  }

  /// A title started while the clear is in flight belongs to the listener's newer request, so the
  /// close that preceded it must neither stop it nor hide it.
  @Test func aStartDuringTheClearIsNotClosed() async {
    let (model, _, sync, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    let bookmark = Self.bookmark(itemID: "item-1")
    bookmarkStore.push(bookmark)
    await Self.waitForDisplayState(model) { $0.displayedItem == bookmark }
    bookmarkStore.clearBookmarkGate.hold()

    let closing = Task { await model.close() }
    await bookmarkStore.clearBookmarkGate.waitUntilParked()
    sync.stubStartSession(.success(Self.preparedPlayback(itemID: "item-2", startPosition: 0)))
    await model.start(itemID: "item-2")
    bookmarkStore.clearBookmarkGate.release()
    await closing.value

    #expect(model.activeItemID == "item-2")
    #expect(model.phase != .idle)
    #expect(sync.calls.contains(.stopSession) == false)
    #expect(bookmarkStore.setBookmarkCalls == ["item-2"])
  }

  /// A start still preparing when the bar is closed must not later write the bookmark back or
  /// consume its queue row: either would undo the close.
  @Test func aStartPreparingAtCloseLeavesNoTrace() async {
    let player = FakePlaybackControlling()
    let sync = FakePlaybackSyncing()
    let bookmarkStore = FakePlaybackBookmarkStoring()
    let queue = FakeListeningQueueStoring()
    let model = PlaybackModel(
      sync: sync, player: player, account: FakeAccountLifecycle(),
      appLifecycle: FakeAppLifecycle(), bookmarkStore: bookmarkStore, listeningQueue: queue)
    sync.holdStartSession()

    let starting = Task { await model.start(itemID: "item-1") }
    await sync.waitForCalls { $0.contains(.startSession(itemID: "item-1", episodeID: nil)) }
    await model.close()
    sync.releaseStartSession(with: .success(Self.preparedPlayback(startPosition: 0)))
    await starting.value

    #expect(model.activeItemID == nil)
    #expect(model.nowPlayingIdentity == nil)
    #expect(bookmarkStore.setBookmarkCalls.isEmpty)
    #expect(
      queue.calls.contains {
        if case .acknowledgeStarted = $0 { return true } else { return false }
      } == false)
  }

  /// Before the native-subscriptions preference has loaded, the bookmark projection does nothing,
  /// so a close routed through it would leave the bar standing.
  @Test func closeClearsTheBarBeforeTheNativePreferenceLoads() async {
    let (model, _, _, bookmarkStore, _, _) = Self.makeModelWithBookmarkStore()
    let bookmark = Self.bookmark(itemID: "item-1")
    bookmarkStore.push(bookmark)
    await Self.waitForDisplayState(model) { $0.displayedItem == bookmark }
    model.presentation.nativeSubscriptionsEnabled = nil

    await model.close()

    #expect(model.displayedItem == nil)
    #expect(model.nowPlayingIdentity == nil)
  }

  /// Counts every write to `nowPlayingIdentity`. One `withObservationTracking` registration fires
  /// once, so it re-arms inside each change; the model only writes the identity when it differs,
  /// so each count is a real step the bar would take.
  @MainActor private static func countIdentityWrites(of model: PlaybackModel, into counter: ChangeCounter) {
    withObservationTracking {
      _ = model.nowPlayingIdentity
    } onChange: {
      counter.mark()
      MainActor.assumeIsolated { countIdentityWrites(of: model, into: counter) }
    }
  }
}
