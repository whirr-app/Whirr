import Foundation
import Persistence
import TestSupport
import Testing

@testable import SyncEngine

/// The SQL behind the base and the claims is `SeriesSuccessorDownloadStoreTests`'s job; these pin
/// the reconciler's own decisions against fakes.
@Suite struct SeriesSuccessorDownloadReconcilerTests {

  // MARK: - Admission

  @Test func policyNeverRequestsNothing() async {
    let world = SeriesSuccessorWorld()
    world.seed()
    await world.preferences.setSeriesAutoDownloadPolicy(.never)

    await world.reconciler().run()

    #expect(world.requested.value.isEmpty)
    #expect(world.store.value.claims.isEmpty)
  }

  @Test func wifiOnlyOnCellularRequestsAndClaimsNothingThenRunsOnceOnWiFi() async {
    let world = SeriesSuccessorWorld()
    world.seed()
    world.network.isConstrainedOrCellular = true
    let subject = world.reconciler()

    await subject.run()
    #expect(world.requested.value.isEmpty)
    #expect(world.store.value.claims.isEmpty)

    world.network.isConstrainedOrCellular = false
    await subject.run()
    #expect(world.requested.value == ["book-2"])
  }

  @Test func alwaysRequestsOnCellular() async {
    let world = SeriesSuccessorWorld()
    world.seed()
    world.network.isConstrainedOrCellular = true
    await world.preferences.setSeriesAutoDownloadPolicy(.always)

    await world.reconciler().run()

    #expect(world.requested.value == ["book-2"])
  }

  @Test func lowPowerModeRequestsAndClaimsNothingEvenWhenPolicyIsAlways() async {
    let world = SeriesSuccessorWorld()
    world.seed()
    await world.preferences.setSeriesAutoDownloadPolicy(.always)
    world.network.isLowPowerMode = true

    await world.reconciler().run()

    #expect(world.requested.value.isEmpty)
    #expect(world.store.value.claims.isEmpty)
  }

  // MARK: - Requests and claims

  @Test func aRequestIsMadeForTheSuccessorThenClaimedAgainstItsBase() async {
    let world = SeriesSuccessorWorld()
    world.seed()

    await world.reconciler().run()

    #expect(world.requested.value == ["book-2"])
    #expect(world.store.value.claims == ["book-2": "book-1"])
  }

  @Test func aClaimedSuccessorIsNotRequestedAgainEvenAfterItsRowIsDeleted() async {
    let world = SeriesSuccessorWorld()
    world.seed()
    let subject = world.reconciler()

    await subject.run()
    // The listener deletes the download: no row, but the claim remains.
    await subject.run()
    await subject.run()

    #expect(world.requested.value == ["book-2"])
  }

  @Test func anExistingRowOfAnyOriginMeansNoRequestAndNoClaim() async {
    let world = SeriesSuccessorWorld()
    world.seed()
    world.downloads.stubCurrentFormatStatus(
      ItemFormatDownloadStatus(audio: .queued), itemId: "book-2")

    await world.reconciler().run()

    #expect(world.requested.value.isEmpty)
    #expect(world.store.value.claims.isEmpty)
  }

  @Test func aFailedRowStillCountsAsARow() async {
    let world = SeriesSuccessorWorld()
    world.seed()
    world.downloads.stubCurrentFormatStatus(
      ItemFormatDownloadStatus(audio: .failed(category: .transport)), itemId: "book-2")

    await world.reconciler().run()

    #expect(world.requested.value.isEmpty)
  }

  @Test func noBaseMeansNothing() async {
    let world = SeriesSuccessorWorld()
    world.seed()
    world.store.withValue { $0.base = nil }

    await world.reconciler().run()

    #expect(world.requested.value.isEmpty)
  }

  @Test func noSuccessorMeansNothing() async {
    let world = SeriesSuccessorWorld()
    world.store.withValue { $0.base = "book-1" }

    await world.reconciler().run()

    #expect(world.requested.value.isEmpty)
    #expect(world.store.value.claims.isEmpty)
  }

  @Test func aFailedBaseReadRequestsNothingAndRecordsAFailure() async {
    let world = SeriesSuccessorWorld()
    world.seed()
    world.store.withValue { $0.failBaseRead = true }

    await world.reconciler().run()

    #expect(world.requested.value.isEmpty)
    #expect(world.diagnostics.recorded.count == 1)
  }

  // MARK: - Failures

  @Test(
    "a permanent planning failure is claimed and not retried",
    arguments: [
      DownloadPlanningError.unknownItem("book-2"), .metadataValidationFailed,
      .podcastEpisodesUnsupported,
    ])
  func aPermanentFailureIsClaimed(error: DownloadPlanningError) async {
    let world = SeriesSuccessorWorld()
    world.seed()
    world.requestError.value = error
    let subject = world.reconciler()

    await subject.run()
    await subject.run()

    #expect(world.requested.value == ["book-2"])
    #expect(world.store.value.claims == ["book-2": "book-1"])
  }

  @Test(
    "a transient failure is not claimed and is retried on the next trigger",
    arguments: [DownloadPlanningError.notAuthenticated, .accountRemovalInProgress])
  func aTransientFailureIsNotClaimed(error: DownloadPlanningError) async {
    let world = SeriesSuccessorWorld()
    world.seed()
    world.requestError.value = error
    let subject = world.reconciler()

    await subject.run()
    #expect(world.store.value.claims.isEmpty)

    world.requestError.value = nil
    await subject.run()

    #expect(world.requested.value == ["book-2", "book-2"])
    #expect(world.store.value.claims == ["book-2": "book-1"])
  }

  @Test func anUnclassifiedErrorIsTreatedAsTransient() async {
    struct Offline: Error {}
    let world = SeriesSuccessorWorld()
    world.seed()
    world.requestError.value = Offline()

    await world.reconciler().run()

    #expect(world.store.value.claims.isEmpty)
  }

  // MARK: - Triggers

  @Test func aChangeOfBaseRunsAPassAfterTheDebounce() async {
    let world = SeriesSuccessorWorld()
    world.seed()
    let subject = world.reconciler()
    let (stream, continuation) = AsyncStream<String?>.makeStream()

    let observing = Task { await subject.runOnChanges(stream, debounce: .milliseconds(10)) }
    continuation.yield("book-1")
    #expect(await waitUntil { world.requested.value == ["book-2"] })

    continuation.finish()
    await observing.value
  }
}
