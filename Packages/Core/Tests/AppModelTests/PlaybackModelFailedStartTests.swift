import Foundation
import PlayerCore
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

/// A start that fails after the coordinator has closed the playing session must not leave that
/// title sounding with no session recording it and no model state presenting it.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PlaybackModelFailedStartTests {
  private typealias Fixtures = PlaybackModelTests

  @Test("a failed start while a title plays stops the player and closes the session")
  func failedStartStopsTheDetachedTitle() async {
    let (model, player, sync, _, _) = Fixtures.makeModel()
    sync.stubStartSession(.success(Fixtures.preparedPlayback(startPosition: 0, source: .local)))
    await model.start(itemID: "item-1")
    #expect(model.loadedItemID == "item-1")
    sync.stubStartSession(.failure(PlaybackCoordinatorError.unknownItem("item-2")))
    let intentCount = player.intents.count
    let callCount = sync.calls.count

    await model.start(itemID: "item-2")

    #expect(Array(player.intents.dropFirst(intentCount)) == [.stop])
    #expect(model.loadedItemID == nil)
    #expect(model.activeItemID == nil)
    #expect(model.phase == .idle)
    #expect(model.startFailureMessage != nil)
    #expect(sync.calls.dropFirst(callCount).contains(.stopSession))
  }

  @Test("a failed start with nothing loaded sends nothing to the player")
  func failedStartWithNothingLoadedSendsNothing() async {
    let (model, player, sync, _, _) = Fixtures.makeModel()
    sync.stubStartSession(.failure(PlaybackCoordinatorError.unknownItem("item-1")))

    await model.start(itemID: "item-1")

    #expect(player.intents.isEmpty)
    #expect(sync.calls.contains(.stopSession) == false)
  }

  @Test("a successful start of the playing title sends no stop")
  func successfulRestartSendsNoStop() async {
    let (model, player, sync, _, _) = Fixtures.makeModel()
    sync.stubStartSession(.success(Fixtures.preparedPlayback(startPosition: 0, source: .local)))
    await model.start(itemID: "item-1")

    await model.start(itemID: "item-1")

    #expect(player.intents.contains(.stop) == false)
  }
}
