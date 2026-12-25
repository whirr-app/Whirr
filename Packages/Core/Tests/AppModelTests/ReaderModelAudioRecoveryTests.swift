import Foundation
import Persistence
import ReaderCore
import TestSupport
import Testing

@testable import AppModel

/// A reader action that needs a missing audiobook asks for it, waits for it, and runs once it is
/// here.
@Suite("Reader audio recovery")
@MainActor
struct ReaderModelAudioRecoveryTests {
  let scenario = PickUpScenario()

  private func readerWithoutAudio(
    readsFromAudio: Bool = false, downloads: FakeDownloadIntents = FakeDownloadIntents(),
    status: ItemDownloadStatus = .notDownloaded
  ) async -> PickUpReader {
    await PickUpReader(
      transcriber: narrating(scenario), readsFromAudio: readsFromAudio, downloadIntents: downloads
    ) { $0.push(status) }
  }

  /// The same, with a word on screen for Listen from here to probe from.
  private func listeningReaderWithoutAudio(
    downloads: FakeDownloadIntents = FakeDownloadIntents(),
    status: ItemDownloadStatus = .notDownloaded
  ) async -> PickUpReader {
    let reader = await readerWithoutAudio(downloads: downloads, status: status)
    reader.renderer.firstVisibleText = BookTextLocation(elementID: "e50")
    return reader
  }

  // MARK: - The missing-audio decision

  @Test(
    "each audio status maps to what the action needs",
    arguments: [
      (ItemDownloadStatus.completed, ReaderAudioNeed.ready),
      (.notDownloaded, .absent),
      (.deleting, .absent),
      (.queued, .waiting(.queued)),
      (.waitingForWiFi, .waiting(.waitingForWiFi)),
      (.downloading(progressFraction: 0.5), .waiting(.downloading(progressFraction: 0.5))),
      (.paused, .stalled(.paused)),
      (.interrupted, .stalled(.interrupted)),
      (.failed(category: .transport), .stalled(.failed(category: .transport))),
    ])
  func needFollowsTheAudioStatus(status: ItemDownloadStatus, need: ReaderAudioNeed) {
    #expect(ReaderAudioNeed(audio: status) == need)
  }

  // MARK: - Visibility

  @Test("the actions show for a book with an audiobook that is not on the phone")
  func actionsShowWithoutTheDownload() async {
    let reader = await readerWithoutAudio()
    #expect(reader.model.canListenFromHere)
  }

  @Test("a book with no audiobook offers neither action")
  func anEbookOnlyBookOffersNothing() async {
    let reader = await PickUpReader(transcriber: narrating(scenario), category: .ebook)
    #expect(reader.model.canListenFromHere == false)
    #expect(reader.model.canReadAlong == false)
  }

  // MARK: - Asking and waiting

  @Test("Listen from Here without the audiobook asks before downloading anything")
  func listenAsksFirst() async {
    let downloads = FakeDownloadIntents()
    let reader = await readerWithoutAudio(downloads: downloads)

    reader.model.listenFromHere()
    await waitUntil { reader.model.pickUp == .needsAudio }

    #expect(reader.model.audioDialogMessage == ReaderCopy.audioDialogMessage(for: .listenFromHere))
    #expect(downloads.calls.isEmpty)
    #expect(reader.audio.loadRequests.isEmpty)
  }

  @Test("confirming downloads the audiobook, waits, then runs the action once")
  func confirmWaitsThenRuns() async {
    let downloads = FakeDownloadIntents()
    let reader = await listeningReaderWithoutAudio(downloads: downloads)
    reader.model.listenFromHere()
    await waitUntil { reader.model.pickUp == .needsAudio }

    reader.model.confirmAudioDownload()
    await waitUntil { downloads.calls == [.requestDownload(itemID: "book-1")] }
    #expect(reader.model.pickUp == .waitingForAudio(.queued))

    reader.audio.push(.downloading(progressFraction: 0.4))
    await waitUntil {
      reader.model.pickUp == .waitingForAudio(.downloading(progressFraction: 0.4))
    }
    #expect(reader.audio.loadRequests.isEmpty)

    reader.audio.push(.completed)
    await reader.settle()

    #expect(reader.audio.localAudioWaits == 1)
    #expect(reader.audio.loadRequests == ["book-1"])
    #expect(downloads.calls == [.requestDownload(itemID: "book-1")])
  }

  @Test("an audiobook already on its way is joined without asking or requesting")
  func anInFlightDownloadIsJoined() async {
    let downloads = FakeDownloadIntents()
    let reader = await readerWithoutAudio(downloads: downloads, status: .queued)

    reader.model.listenFromHere()
    await waitUntil { reader.model.pickUp == .waitingForAudio(.queued) }

    #expect(downloads.calls.isEmpty)
  }

  @Test("a held download names its reason and offers Try Again, which never deletes")
  func aStalledDownloadRetries() async {
    let downloads = FakeDownloadIntents()
    let reader = await readerWithoutAudio(
      downloads: downloads, status: .failed(category: .transport))

    reader.model.listenFromHere()
    await waitUntil { reader.model.pickUp == .waitingForAudio(.failed(category: .transport)) }
    reader.model.retryAudioDownload()

    await waitUntil { downloads.calls == [.resumeItemDownload(itemID: "book-1")] }
  }

  @Test("a request the download system refuses says so and drops the action")
  func aRefusedRequestExplains() async {
    let downloads = FakeDownloadIntents()
    let reader = await readerWithoutAudio(downloads: downloads)
    reader.model.listenFromHere()
    await waitUntil { reader.model.pickUp == .needsAudio }
    downloads.stubNextCall(throwing: CancellationError())

    reader.model.confirmAudioDownload()

    await waitUntil { reader.model.pickUp == .audioRequestFailed }
    reader.audio.push(.completed)
    #expect(reader.audio.loadRequests.isEmpty)
  }

  // MARK: - Stopping the wait

  @Test("dismissing stops waiting without cancelling the download")
  func dismissKeepsTheDownload() async {
    let downloads = FakeDownloadIntents()
    let reader = await readerWithoutAudio(downloads: downloads)
    reader.model.listenFromHere()
    await waitUntil { reader.model.pickUp == .needsAudio }
    reader.model.confirmAudioDownload()
    await waitUntil { downloads.calls.count == 1 }

    reader.model.dismissPickUp()
    reader.audio.push(.completed)
    await reader.settle()

    #expect(reader.model.pickUp == nil)
    #expect(reader.audio.loadRequests.isEmpty)
    #expect(downloads.calls == [.requestDownload(itemID: "book-1")])
  }

  @Test("turning the page ends the wait")
  func aPageTurnEndsTheWait() async {
    let reader = await readerWithoutAudio(status: .queued)
    reader.model.listenFromHere()
    await waitUntil { reader.model.pickUp == .waitingForAudio(.queued) }

    await reader.model.turnPage(.right)
    reader.audio.push(.completed)
    await reader.settle()

    #expect(reader.model.pickUp == nil)
    #expect(reader.audio.loadRequests.isEmpty)
  }

  @Test("a newer request replaces the waiting one")
  func aNewerRequestReplacesTheOlder() async {
    let reader = await PickUpReader(
      transcriber: narrating(scenario), readAlong: FakeReadAlongPlayback(source: scenario.source)
    ) { $0.push(.queued) }
    reader.model.listenFromHere()
    await waitUntil { reader.model.pickUp == .waitingForAudio(.queued) }

    reader.model.startReadAlong()

    #expect(reader.model.pendingPickUp == .readAlong(fromPage: true))
  }

  @Test("audio that arrives in the background waits for the app to come back")
  func backgroundHoldsTheAction() async {
    let reader = await listeningReaderWithoutAudio(status: .queued)
    reader.model.listenFromHere()
    await waitUntil { reader.model.pickUp == .waitingForAudio(.queued) }

    reader.lifecycle.simulateBackground()
    await waitUntil { reader.model.isInBackground }
    reader.audio.push(.completed)
    await reader.settle()
    #expect(reader.audio.loadRequests.isEmpty)

    reader.lifecycle.simulateForeground()
    await waitUntil { reader.audio.loadRequests == ["book-1"] }
  }

  // MARK: - The player's Read from Here

  @Test("the player's Read from Here asks for a missing audiobook in the reader")
  func readFromPlayheadAsks() async {
    let reader = await readerWithoutAudio(readsFromAudio: true)

    await waitUntil { reader.model.pickUp == .needsAudio }
    #expect(
      reader.model.audioDialogMessage == ReaderCopy.audioDialogMessage(for: .readFromPlayhead))
    #expect(reader.audio.offerRequests.isEmpty)
  }

  @Test("the player's Read from Here takes a fresh request once the audio is here")
  func readFromPlayheadTakesTheRequestOnRun() async {
    let scenario = scenario
    let reader = await PickUpReader(transcriber: narrating(scenario), readsFromAudio: true) {
      $0.offerRequest = ReaderPickUpRequest(source: scenario.source, playhead: 1_000)
    }
    await reader.settle()

    #expect(reader.audio.offerRequests == ["book-1"])
    #expect(reader.renderer.goToTextElementIDs.isEmpty == false)
  }

  @Test("Go There whose audiobook was removed asks for it instead of failing")
  func anOfferThatLostItsAudioRecovers() async {
    let scenario = scenario
    let reader = await PickUpReader(
      transcriber: narrating(scenario), mayOfferPickUp: true
    ) {
      $0.offerInputs = ReaderModelPickUpOfferTests.listenedLast
      $0.offerRequest = ReaderPickUpRequest(source: scenario.source, playhead: 1_000)
    }
    #expect(reader.model.pickUp == .offered)
    reader.audio.offerRequest = nil
    reader.audio.isDownloaded = false

    reader.model.goThere()

    await waitUntil { reader.model.pickUp == .needsAudio }
  }
}
