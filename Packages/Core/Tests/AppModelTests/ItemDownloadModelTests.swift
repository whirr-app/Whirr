import Foundation
import Persistence
import TestSupport
import Testing

@testable import AppModel
@testable import SyncEngine

/// `ItemDownloadModel` renders one state per item from `DownloadReading
/// .observeItemDownloadStatus` and forwards download/pause/resume/remove intents to
/// `DownloadIntents`. It never talks to the network itself.
@MainActor
@Suite struct ItemDownloadModelTests {

  private static let itemID = "item-1"

  @Test(arguments: [false, true])
  func releasingDetailEndsBothObservations(suspendSeed: Bool) async throws {
    let reading = FakeDownloadReading()
    if suspendSeed { reading.asyncStatusGate.hold() }
    defer {
      reading.asyncStatusGate.release(.completed)
      reading.finishItemObservations(itemId: Self.itemID)
    }
    var model: ItemDownloadModel? = ItemDownloadModel(
      itemID: Self.itemID, downloadReading: reading, downloadIntents: FakeDownloadIntents())
    weak let observed = model
    if suspendSeed { await reading.asyncStatusGate.waitUntilParked() }
    try #require(
      await waitUntil {
        model?.hasResolvedFormatStatus == true && model?.hasResolvedInitialStatus == !suspendSeed
      })

    model = nil
    try #require(observed == nil)
    if suspendSeed { reading.asyncStatusGate.release(.completed) }
    await reading.itemObservationTerminations.waitUntil(count: 2)
    #expect(reading.itemObservationTerminations.count == 2)
  }

  @Test func noAPICallHappensOnConstruction() {
    let reading = FakeDownloadReading()
    let intents = FakeDownloadIntents()
    _ = ItemDownloadModel(itemID: Self.itemID, downloadReading: reading, downloadIntents: intents)

    #expect(intents.calls.isEmpty)
  }

  @Test func initializerDoesNotReadDownloadStatusSynchronously() {
    let reading = FakeDownloadReading()
    _ = ItemDownloadModel(
      itemID: Self.itemID, downloadReading: reading, downloadIntents: FakeDownloadIntents())

    #expect(reading.synchronousReadCount == 0)
  }

  @Test func observedStatusWinsOverAnOlderAsyncSeed() async {
    let reading = FakeDownloadReading()
    reading.asyncStatusGate.hold()
    let model = ItemDownloadModel(
      itemID: Self.itemID, downloadReading: reading, downloadIntents: FakeDownloadIntents())

    #expect(await waitUntil(timeout: 0.1) { reading.asyncReadStarted })

    reading.pushStatus(.completed, itemId: Self.itemID)
    reading.asyncStatusGate.release(.queued)

    #expect(await waitUntil { reading.asyncReadCompleted })
    // Only the settled value is a guarantee. Whether the stale `.queued` seed is ever visible in
    // between depends on how quickly the observation loop is scheduled, so requiring this test to
    // catch that transient would assert a race rather than the contract. Were the seed applied
    // after the observed status instead, this wait would time out on a latched `.queued`.
    #expect(await waitUntil { model.status == .completed })
    #expect(reading.asyncReadStarted)
    #expect(model.status == .completed)
  }

  @Test("the item model exposes live status for each requested format")
  func observedFormatStatusUpdatesIndependently() async {
    let (model, reading, _) = makeModel()
    let status = ItemFormatDownloadStatus(audio: .completed, ebook: .queued)

    reading.pushFormatStatus(status, itemId: Self.itemID)

    #expect(await waitUntil { model.formatStatus == status })
    #expect(model.formatStatus.audio == .completed)
    #expect(model.formatStatus.ebook == .queued)
    #expect(model.isDownloaded == false, "one incomplete format keeps the item partial")
  }

  @Test("the initial download state arrives without a synchronous read")
  func initialStatusArrivesAsynchronously() async {
    let reading = FakeDownloadReading()
    reading.stubCurrentStatus(.completed)
    let model = ItemDownloadModel(
      itemID: Self.itemID, downloadReading: reading, downloadIntents: FakeDownloadIntents())

    #expect(model.hasResolvedInitialStatus == false)
    #expect(await waitUntil { model.status == .completed })
    #expect(model.status == .completed)
    #expect(model.hasResolvedInitialStatus)
  }

  @Test("the placeholder is not marked resolved while the initial read is suspended")
  func initialStatusRemainsUnresolvedUntilTheAsyncSeedArrives() async {
    let reading = FakeDownloadReading()
    reading.asyncStatusGate.hold()
    let model = ItemDownloadModel(
      itemID: Self.itemID, downloadReading: reading, downloadIntents: FakeDownloadIntents())

    #expect(await waitUntil(timeout: 0.1) { reading.asyncReadStarted })
    #expect(model.status == .notDownloaded)
    #expect(model.hasResolvedInitialStatus == false)

    reading.asyncStatusGate.release(.completed)

    #expect(await waitUntil { model.hasResolvedInitialStatus })
    #expect(model.status == .completed)
  }

  @Test("a warm seed resolves the status at construction, without waiting for the read")
  func aWarmSeedIsAppliedSynchronously() async {
    let reading = FakeDownloadReading()
    reading.asyncStatusGate.hold()
    let model = ItemDownloadModel(
      itemID: Self.itemID, initialStatus: .completed, downloadReading: reading,
      downloadIntents: FakeDownloadIntents())

    // Nothing has been awaited: the control this feeds renders its destructive branch on the very
    // first frame instead of hiding until the database answers.
    #expect(model.status == .completed)
    #expect(model.hasResolvedInitialStatus)
    #expect(await waitUntil(timeout: 0.1) { reading.asyncReadStarted })
    #expect(model.status == .completed)
    // Answer the parked read so its watchdog does not fire later, inside another test.
    reading.asyncStatusGate.release(.completed)
  }

  @Test("the observed status still wins over a warm seed")
  func observedStatusOverridesAWarmSeed() async {
    let reading = FakeDownloadReading()
    reading.asyncStatusGate.hold()
    let model = ItemDownloadModel(
      itemID: Self.itemID, initialStatus: .completed, downloadReading: reading,
      downloadIntents: FakeDownloadIntents())
    #expect(model.status == .completed)

    reading.asyncStatusGate.release(.notDownloaded)
    reading.pushStatus(.downloading(progressFraction: 0.4), itemId: Self.itemID)

    #expect(await waitUntil { model.status == .downloading(progressFraction: 0.4) })
  }

  @Test func notDownloadedShowsExactCopy() async {
    let (model, reading, _) = makeModel()
    reading.pushStatus(.notDownloaded, itemId: Self.itemID)
    await waitUntil { model.status == .notDownloaded }

    #expect(model.statusText == ItemDownloadCopy.notDownloaded)
    #expect(model.isDownloaded == false)
    #expect(model.isAvailableOffline == false)
  }

  @Test func waitingForWiFiShowsTheCellularOptInExplanation() async {
    let (model, reading, _) = makeModel()
    reading.pushStatus(.waitingForWiFi, itemId: Self.itemID)
    await waitUntil { model.status == .waitingForWiFi }

    #expect(model.statusText == ItemDownloadCopy.waitingForWiFi)
    #expect(
      model.statusText.contains("Wi-Fi"),
      "the cellular-opt-in explanation must mention Wi-Fi")
    #expect(
      model.statusText.contains("Settings"),
      "the cellular-opt-in explanation must point at where cellular downloads are enabled")
  }

  @Test func queuedShowsExactCopy() async {
    let (model, reading, _) = makeModel()
    reading.pushStatus(.queued, itemId: Self.itemID)
    await waitUntil { model.status == .queued }

    #expect(model.statusText == ItemDownloadCopy.queued)
  }

  @Test func downloadingShowsProgressInTheCopy() async {
    let (model, reading, _) = makeModel()
    reading.pushStatus(.downloading(progressFraction: 0.42), itemId: Self.itemID)
    await waitUntil {
      if case .downloading = model.status { return true }
      return false
    }

    #expect(model.statusText == ItemDownloadCopy.downloading(progressFraction: 0.42))
    #expect(model.statusText.contains("42"))
  }

  @Test func pausedShowsExactCopy() async {
    let (model, reading, _) = makeModel()
    reading.pushStatus(.paused, itemId: Self.itemID)
    await waitUntil { model.status == .paused }

    #expect(model.statusText == ItemDownloadCopy.paused)
  }

  @Test func pausedAuthShowsExactCopy() async {
    let (model, reading, _) = makeModel()
    reading.pushStatus(.pausedAuth, itemId: Self.itemID)
    await waitUntil { model.status == .pausedAuth }

    #expect(model.statusText == ItemDownloadCopy.pausedAuth)
  }

  @Test func interruptedShowsExactCopy() async {
    let (model, reading, _) = makeModel()
    reading.pushStatus(.interrupted, itemId: Self.itemID)
    await waitUntil { model.status == .interrupted }

    #expect(model.statusText == ItemDownloadCopy.interrupted)
  }

  @Test func completedShowsExactCopyAndSetsDownloadedOfflineBadges() async {
    let (model, reading, _) = makeModel()
    reading.pushStatus(.completed, itemId: Self.itemID)
    await waitUntil { model.status == .completed }

    #expect(model.statusText == ItemDownloadCopy.completed)
    #expect(model.isDownloaded)
    #expect(model.isAvailableOffline)
  }

  @Test(
    "failed shows a distinct message per category, including lowDisk and validation",
    arguments: DownloadErrorCategory.allCases
  )
  func failedShowsDistinctCopyPerCategory(category: DownloadErrorCategory) async {
    let (model, reading, _) = makeModel()
    reading.pushStatus(.failed(category: category), itemId: Self.itemID)
    await waitUntil { model.status == .failed(category: category) }

    #expect(model.statusText == ItemDownloadCopy.failed(category: category))
  }

  @Test func aFailureWithAScheduledRetrySaysItWillRetryAutomatically() async {
    let (model, reading, _) = makeModel()
    let status = ItemDownloadStatus.failed(category: .transport, retryScheduled: true)
    reading.pushStatus(status, itemId: Self.itemID)
    await waitUntil { model.status == status }

    #expect(model.statusText == "Download failed. It will retry automatically.")
    #expect(ItemDownloadCopy.text(for: status) == ItemDownloadCopy.failedRetryScheduled)
    #expect(ItemDownloadCopy.retryScheduledReason == "It will retry automatically.")
    #expect(ItemDownloadCopy.failedRetryScheduled.hasSuffix(ItemDownloadCopy.retryScheduledReason))
    #expect(ItemDownloadCopy.shortText(for: status) == ItemDownloadCopy.shortRetryScheduled)
  }

  @Test(arguments: DownloadErrorCategory.allCases)
  func anUnflaggedFailureKeepsTodaysCopy(category: DownloadErrorCategory) {
    let status = ItemDownloadStatus.failed(category: category, retryScheduled: false)
    #expect(ItemDownloadCopy.text(for: status) == ItemDownloadCopy.failed(category: category))
    #expect(ItemDownloadCopy.shortText(for: status) == ItemDownloadCopy.shortFailed(category: category))
    #expect(status == .failed(category: category))
  }

  @Test func everyFailureCategoryHasADistinctMessage() {
    let categories = DownloadErrorCategory.allCases
    let messages = Set(categories.map(ItemDownloadCopy.failed(category:)))
    let shortMessages = Set(categories.map(ItemDownloadCopy.shortFailed(category:)))
    #expect(messages.count == categories.count, "two categories must never share a message")
    #expect(shortMessages.count == categories.count, "two categories must never share a short message")
  }

  /// A size mismatch is the server's catalogue disagreeing with its own file, which no retry on
  /// the phone clears, so the copy must send the listener to the server rather than to Try Again.
  @Test func aSizeMismatchSendsTheListenerToRescanOnTheServer() {
    let reason = ItemDownloadCopy.failureReason(category: .sizeMismatch)
    #expect(reason.localizedStandardContains("re-scan"))
    #expect(reason.localizedStandardContains("remove"))
    #expect(reason.localizedStandardContains("download again"))
    #expect(!reason.localizedStandardContains("try again"))
    #expect(reason.localizedStandardContains("server"))
  }

  @Test func deletingShowsExactCopyAndDisablesEveryIntentUntilRemovalFinishes() async {
    let (model, reading, intents) = makeModel()
    reading.pushStatus(.deleting, itemId: Self.itemID)
    await waitUntil { model.status == .deleting }

    #expect(model.statusText == ItemDownloadCopy.deleting)
    #expect(model.isActionable == false)

    await model.requestDownload()
    await model.pause()
    await model.resume()
    await model.remove()

    #expect(intents.calls.isEmpty, "every intent must be a no-op while deleting")
  }

  @Test("an audiobook-category download uses the audio intent")
  func audiobookCategoryRequestDownloadUsesAudioIntent() async {
    let (model, reading, intents) = makeModel()
    reading.pushStatus(.notDownloaded, itemId: Self.itemID)
    await waitUntil { model.status == .notDownloaded }

    await model.requestDownload(category: .audiobook)

    #expect(intents.calls == [.requestDownload(itemID: Self.itemID)])
  }

  @Test("an ebook-category download uses the ebook intent, never the audio intent")
  func ebookCategoryRequestDownloadUsesEbookIntent() async {
    let (model, reading, intents) = makeModel()
    reading.pushStatus(.notDownloaded, itemId: Self.itemID)
    await waitUntil { model.status == .notDownloaded }

    await model.requestDownload(category: .ebook)

    #expect(intents.calls == [.requestEbookDownload(itemID: Self.itemID)])
  }

  @Test("explicit format requests expose audio, ebook, and concurrent both intents")
  func explicitFormatRequestsForwardToTheMatchingIntents() async {
    let (model, reading, intents) = makeModel()
    reading.pushStatus(.notDownloaded, itemId: Self.itemID)
    await waitUntil { model.status == .notDownloaded }

    await model.requestAudioDownload()
    await model.requestEbookDownload()
    await model.requestBothDownloads()

    #expect(intents.calls.count == 4)
    #expect(intents.calls[0] == .requestDownload(itemID: Self.itemID))
    #expect(intents.calls[1] == .requestEbookDownload(itemID: Self.itemID))
    let bothCalls = Array(intents.calls.dropFirst(2))
    #expect(bothCalls.count == 2)
    #expect(bothCalls.contains(.requestDownload(itemID: Self.itemID)))
    #expect(bothCalls.contains(.requestEbookDownload(itemID: Self.itemID)))
  }

  @Test func pauseForwardsExactlyOnce() async {
    let (model, reading, intents) = makeModel()
    reading.pushStatus(.downloading(progressFraction: 0.1), itemId: Self.itemID)
    await waitUntil {
      if case .downloading = model.status { return true }
      return false
    }

    await model.pause()

    #expect(intents.calls == [.pauseItemDownload(itemID: Self.itemID)])
  }

  @Test func resumeForwardsExactlyOnce() async {
    let (model, reading, intents) = makeModel()
    reading.pushStatus(.paused, itemId: Self.itemID)
    await waitUntil { model.status == .paused }

    await model.resume()

    #expect(intents.calls == [.resumeItemDownload(itemID: Self.itemID)])
  }

  @Test func removeForwardsExactlyOnce() async {
    let (model, reading, intents) = makeModel()
    reading.pushStatus(.completed, itemId: Self.itemID)
    await waitUntil { model.status == .completed }

    await model.remove()

    #expect(
      intents.calls == [.purgeItemDownload(itemID: Self.itemID, source: .itemDetail)])
  }

  // MARK: - A partial pair's removal keeps the completed format

  @Test(
    "cancelling the audiobook beside a downloaded ebook purges only the audio",
    arguments: [
      ItemDownloadStatus.queued, .waitingForWiFi, .downloading(progressFraction: 0.4), .paused,
      .failed(category: .transport, retryScheduled: false),
    ])
  func removalBesideACompletedEbookPurgesOnlyAudio(audio: ItemDownloadStatus) async {
    let (model, reading, intents) = makeModel()
    let formats = ItemFormatDownloadStatus(audio: audio, ebook: .completed)
    reading.pushFormatStatus(formats, itemId: Self.itemID)
    await waitUntil { model.formatStatus == formats }

    await model.remove()

    #expect(intents.calls == [.purgeItemAudioDownload(itemID: Self.itemID, source: .itemDetail)])
  }

  @Test("cancelling the ebook beside downloaded audio purges only the ebook")
  func removalBesideCompletedAudioPurgesOnlyTheEbook() async {
    let (model, reading, intents) = makeModel()
    let formats = ItemFormatDownloadStatus(audio: .completed, ebook: .queued)
    reading.pushFormatStatus(formats, itemId: Self.itemID)
    await waitUntil { model.formatStatus == formats }

    await model.remove()

    #expect(intents.calls == [.purgeEbookDownload(itemID: Self.itemID, source: .itemDetail)])
  }

  @Test(
    "removal stays item-wide unless one format is complete and the other has its own row",
    arguments: [
      ItemFormatDownloadStatus(audio: .completed, ebook: .completed),
      ItemFormatDownloadStatus(audio: .completed, ebook: .notDownloaded),
      ItemFormatDownloadStatus(audio: .notDownloaded, ebook: .completed),
      ItemFormatDownloadStatus(audio: .queued, ebook: .downloading(progressFraction: 0.2)),
      ItemFormatDownloadStatus(audio: .queued, ebook: .notDownloaded),
      ItemFormatDownloadStatus(),
    ])
  func removalScopeIsItemWideOtherwise(formats: ItemFormatDownloadStatus) {
    #expect(ItemDownloadModel.removalScope(for: formats) == .both)
  }

  // MARK: - Format status resolution

  @Test("the format status is unresolved until its own read returns")
  func formatStatusResolvesOnlyFromItsOwnRead() async {
    let reading = FakeDownloadReading()
    reading.stubCurrentFormatStatus(
      ItemFormatDownloadStatus(audio: .notDownloaded, ebook: .completed), itemId: Self.itemID)
    let model = ItemDownloadModel(
      itemID: Self.itemID, initialStatus: .completed, downloadReading: reading,
      downloadIntents: FakeDownloadIntents())

    // The aggregate seed resolves at once; the placeholder formats ("neither") must not.
    #expect(model.hasResolvedInitialStatus)
    #expect(model.hasResolvedFormatStatus == false)
    #expect(await waitUntil { model.hasResolvedFormatStatus })
    #expect(model.formatStatus.ebook == .completed)
  }

  @Test("a seeded format status is resolved at construction")
  func aSeededFormatStatusIsResolved() {
    let model = ItemDownloadModel(
      itemID: Self.itemID, initialFormatStatus: ItemFormatDownloadStatus(),
      downloadReading: FakeDownloadReading(), downloadIntents: FakeDownloadIntents())

    #expect(model.hasResolvedFormatStatus)
  }

  // MARK: - Failed intents are never silent

  @Test func aRejectedDownloadPlanSurfacesItsOwnActionableMessage() async {
    let (model, reading, intents) = makeModel()
    reading.pushStatus(.notDownloaded, itemId: Self.itemID)
    await waitUntil { model.status == .notDownloaded }
    intents.stubNextCall(throwing: DownloadPlanningError.metadataValidationFailed)

    await model.requestDownload()

    #expect(
      model.actionErrorMessage
        == ItemDownloadCopy.actionFailed(.download, error: DownloadPlanningError.metadataValidationFailed))
    #expect(model.actionErrorMessage?.isEmpty == false, "a failed tap must never look like nothing happened")
  }

  /// None of the three ebook planning refusals clears by tapping Download again, so the generic
  /// per-action retry line would be advice that cannot work. Each names its own cause.
  @Test func eachEbookPlanningRefusalExplainsItselfRatherThanSayingTryAgain() async {
    struct Opaque: Error {}
    let generic = ItemDownloadCopy.actionFailed(.download, error: Opaque())
    let messages = [
      EbookDownloadPlanningError.ebookFileUnavailable,
      .unsupportedEbookFormat,
      .missingExpectedSize,
    ].map { ItemDownloadCopy.actionFailed(.download, error: $0) }

    #expect(Set(messages).count == 3, "two different causes never share a message")
    #expect(messages.contains(generic) == false)
    #expect(messages.allSatisfy { $0.isEmpty == false })
  }

  @Test func aFailedEbookPlanReachesTheModelsOwnMessage() async {
    let (model, reading, intents) = makeModel()
    reading.pushStatus(.notDownloaded, itemId: Self.itemID)
    await waitUntil { model.status == .notDownloaded }
    intents.stubNextCall(throwing: EbookDownloadPlanningError.missingExpectedSize)

    await model.requestDownload()

    #expect(
      model.actionErrorMessage
        == ItemDownloadCopy.actionFailed(
          .download, error: EbookDownloadPlanningError.missingExpectedSize))
  }

  @Test func eachFailedActionExplainsThatActionSpecifically() async {
    let (model, reading, intents) = makeModel()
    reading.pushStatus(.completed, itemId: Self.itemID)
    await waitUntil { model.status == .completed }
    struct Opaque: Error {}
    intents.stubNextCall(throwing: Opaque())

    await model.remove()

    #expect(model.actionErrorMessage == ItemDownloadCopy.actionFailed(.remove, error: Opaque()))
    #expect(
      ItemDownloadCopy.actionFailed(.remove, error: Opaque())
        != ItemDownloadCopy.actionFailed(.download, error: Opaque()),
      "two different actions never share a failure message")
  }

  @Test func aSucceedingActionClearsAPreviousFailure() async {
    let (model, reading, intents) = makeModel()
    reading.pushStatus(.notDownloaded, itemId: Self.itemID)
    await waitUntil { model.status == .notDownloaded }
    struct Opaque: Error {}
    intents.stubNextCall(throwing: Opaque())
    await model.requestDownload()
    #expect(model.actionErrorMessage != nil)

    intents.stubNextCall(throwing: nil)
    await model.requestDownload()

    #expect(model.actionErrorMessage == nil)
  }

  @Test func dismissingTheFailureClearsIt() async {
    let (model, reading, intents) = makeModel()
    reading.pushStatus(.notDownloaded, itemId: Self.itemID)
    await waitUntil { model.status == .notDownloaded }
    struct Opaque: Error {}
    intents.stubNextCall(throwing: Opaque())
    await model.requestDownload()

    model.dismissActionError()

    #expect(model.actionErrorMessage == nil)
  }

  // MARK: - Helpers

  private func makeModel() -> (ItemDownloadModel, FakeDownloadReading, FakeDownloadIntents) {
    let reading = FakeDownloadReading()
    let intents = FakeDownloadIntents()
    let model = ItemDownloadModel(itemID: Self.itemID, downloadReading: reading, downloadIntents: intents)
    return (model, reading, intents)
  }
}

extension FakeDownloadReading {
  fileprivate var asyncReadStarted: Bool { statusReads.calls.contains(.asyncStarted) }
  fileprivate var asyncReadCompleted: Bool { statusReads.calls.contains(.asyncCompleted) }
  fileprivate var synchronousReadCount: Int {
    statusReads.calls.filter { $0 == .synchronous }.count
  }
}

/// The two offline-playback copy strings in `PlaybackCopy`. They belong to item-download and
/// offline-play states but stay in `PlaybackCopy` because `PlaybackModel.startFailureMessage`, not
/// `ItemDownloadModel` (whose own catalog is `ItemDownloadCopy`), is what renders them.
@Suite struct PlaybackOfflineCopyTests {
  @Test func localSourceUnavailableExplainsTheInFlightRemoval() {
    let message = PlaybackCopy.startFailureMessage(
      for: PlaybackCoordinatorError.localSourceUnavailable(itemID: "item-1"))
    #expect(message == "This download is being removed. Try again once it finishes.")
  }

  @Test func unplayableOfflineExplainsThereIsNoWayToPlayRightNow() {
    let message = PlaybackCopy.startFailureMessage(
      for: PlaybackCoordinatorError.unplayableOffline(itemID: "item-1"))
    #expect(message == "This title isn't downloaded and the server can't be reached right now.")
  }
}
