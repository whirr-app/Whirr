import Testing

@testable import AppModel

/// Why a recompute is owed, which decides what may run ahead of it: one owed only to decodes lets
/// a transcription start and Check Now retire; one the listener asked for runs on battery. A
/// reason only ever raises what is owed, a finished recompute clears it, and the overnight expiry
/// takes away only the listener's claim.
extension AdSkipCoordinatorTests {

  @Test func nothingIsOwedBeforeAnyReason() async throws {
    let coordinator = try Harness().coordinator
    #expect(await coordinator.isRecomputePending == false)
    #expect(await coordinator.isRecomputeOwedOnlyToDecodes == false)
    #expect(await coordinator.isListenerRecomputeOwed == false)
  }

  @Test func anyOtherReasonMakesADecodesOnlyRecomputeFullyOwed() async throws {
    let coordinator = try Harness().coordinator
    await coordinator.oweRecomputeOnlyToDecodes()
    #expect(await coordinator.isRecomputeOwedOnlyToDecodes)

    await coordinator.forceRecompute()
    #expect(await coordinator.isRecomputePending)
    #expect(await coordinator.isRecomputeOwedOnlyToDecodes == false)
    #expect(await coordinator.isListenerRecomputeOwed == false)
  }

  @Test func theListenersReasonMakesADecodesOnlyRecomputeTheListeners() async throws {
    let coordinator = try Harness().coordinator
    await coordinator.oweRecomputeOnlyToDecodes()

    await coordinator.recomputeAgainIfMarksRemoved(since: -1)
    #expect(await coordinator.isRecomputePending)
    #expect(await coordinator.isRecomputeOwedOnlyToDecodes == false)
    #expect(await coordinator.isListenerRecomputeOwed)
  }

  @Test func anotherReasonLeavesTheListenersRecomputeTheListeners() async throws {
    let coordinator = try Harness().coordinator
    await coordinator.recomputeAgainIfMarksRemoved(since: -1)

    await coordinator.forceRecompute()
    #expect(await coordinator.isListenerRecomputeOwed)
    #expect(await coordinator.isRecomputeOwedOnlyToDecodes == false)
  }

  @Test func theOvernightExpiryLeavesTheListenersRecomputeOwedAsAnyOther() async throws {
    let coordinator = try Harness().coordinator
    await coordinator.recomputeAgainIfMarksRemoved(since: -1)

    await coordinator.suspendForExpiry()
    #expect(await coordinator.isRecomputePending)
    #expect(await coordinator.isListenerRecomputeOwed == false)
    #expect(await coordinator.isRecomputeOwedOnlyToDecodes == false)
  }

  @Test func theOvernightExpiryLeavesADecodesOnlyRecomputeDecodesOnly() async throws {
    let coordinator = try Harness().coordinator
    await coordinator.oweRecomputeOnlyToDecodes()

    await coordinator.suspendForExpiry()
    #expect(await coordinator.isRecomputePending)
    #expect(await coordinator.isRecomputeOwedOnlyToDecodes)
  }

  @Test func theOvernightExpiryOwesNothingNew() async throws {
    let coordinator = try Harness().coordinator
    await coordinator.suspendForExpiry()
    #expect(await coordinator.isRecomputePending == false)
  }

}

extension AdSkipCoordinator {
  /// The state a pass leaves after storing decodes for new downloads on charge.
  fileprivate func oweRecomputeOnlyToDecodes() {
    pendingRecompute = .decodesOnly
  }
}
