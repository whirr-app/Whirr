import AdSkip
import Foundation
import ReaderCore
import TestSupport
import Testing

@testable import AppModel

/// The pick-up offer: opening a book listened past its page offers Go
/// There, which runs Read from here; moving the page withdraws it.
@MainActor
@Suite struct ReaderModelPickUpOfferTests {
  let scenario = PickUpScenario()

  static let listenedLast = ReaderPickUpOfferInputs(
    lastListenedAt: Date(timeIntervalSince1970: 2_000),
    lastReadAt: Date(timeIntervalSince1970: 1_000), audioFraction: 0.4, ebookFraction: 0.1,
    isAudioDownloaded: true, durationSeconds: 3_600)

  private func offeredReader(
    mayOfferPickUp: Bool = true, offersPickUp: Bool = true,
    inputs: ReaderPickUpOfferInputs? = listenedLast
  ) async -> PickUpReader {
    let scenario = scenario
    return await PickUpReader(
      transcriber: narrating(scenario), mayOfferPickUp: mayOfferPickUp,
      offersPickUp: offersPickUp
    ) {
      $0.offerInputs = inputs
      $0.offerRequest = ReaderPickUpRequest(source: scenario.source, playhead: 1_000)
    }
  }

  @Test func openingABookListenedPastItsPageOffersGoThere() async {
    let reader = await offeredReader()
    #expect(reader.model.pickUp == .offered)
    #expect(reader.audio.offerRequests.isEmpty)
    // The banner names 18 minutes.
    #expect(abs((reader.model.pickUpOfferGap ?? 0) - 1_080) < 0.01)
  }

  @Test func onlyThePlainReadPathOffers() async {
    #expect(await offeredReader(mayOfferPickUp: false).model.pickUp == nil)
  }

  @Test func theSettingSwitchesTheOfferOff() async {
    #expect(await offeredReader(offersPickUp: false).model.pickUp == nil)
  }

  @Test func readingLastDoesNotOffer() async {
    var inputs = Self.listenedLast
    inputs.lastReadAt = Date(timeIntervalSince1970: 3_000)
    #expect(await offeredReader(inputs: inputs).model.pickUp == nil)
    #expect(await offeredReader(inputs: nil).model.pickUp == nil)
  }

  @Test func goThereTakesTheRequestThenLandsOnTheAudiosPlace() async {
    let reader = await offeredReader()
    reader.renderer.firstVisibleText = BookTextLocation(elementID: "e10")

    reader.model.goThere()
    await reader.settle()

    #expect(reader.audio.offerRequests == ["book-1"])
    #expect(reader.model.pickUp == nil)
    #expect(reader.renderer.goToTextElementIDs == ["e41"])
  }

  /// The audio's place is behind the page, so the reader stays and says so.
  @Test func goThereBehindThePageStays() async {
    let reader = await offeredReader()
    reader.renderer.firstVisibleText = BookTextLocation(elementID: "e50")

    reader.model.goThere()
    await reader.settle()

    #expect(reader.model.pickUp == .alreadyPast)
    #expect(reader.renderer.goToTextElementIDs.isEmpty)
    reader.model.dismissPickUp()
    #expect(reader.model.pickUp == nil)
  }

  @Test func goThereWithoutTheAudioFails() async {
    let reader = await offeredReader()
    reader.audio.offerRequest = nil

    reader.model.goThere()
    await reader.settle()

    #expect(reader.model.pickUp == .failed)
    #expect(reader.renderer.goToTextElementIDs.isEmpty)
  }

  /// A declined speech-model install must not pause or replace what is playing, so the request
  /// waits for the asset.
  @Test func aMissingSpeechModelIsOfferedBeforeTheAudioIsTaken() async {
    let scenario = scenario
    let reader = await PickUpReader(
      transcriber: narrating(scenario), asset: .downloadable, mayOfferPickUp: true
    ) {
      $0.offerInputs = Self.listenedLast
      $0.offerRequest = ReaderPickUpRequest(source: scenario.source, playhead: 1_000)
    }

    reader.model.goThere()
    await reader.settle()
    #expect(reader.model.pickUp == .needsAsset)
    #expect(reader.audio.offerRequests.isEmpty)

    reader.model.installPickUpAsset()
    await reader.settle()
    await reader.settle()
    #expect(reader.audio.offerRequests == ["book-1"])
    #expect(reader.renderer.goToTextElementIDs == ["e41"])
  }

  /// Moving the page is the reader's answer.
  @Test func movingThePageWithdrawsTheOffer() async {
    let swiped = await offeredReader()
    swiped.model.pageSwiped()
    #expect(swiped.model.pickUp == nil)
    #expect(swiped.model.pickUpOfferGap == nil)

    let turned = await offeredReader()
    await turned.model.turnPage(.right)
    #expect(turned.model.pickUp == nil)

    let jumped = await offeredReader()
    await jumped.model.goToSearchHit(id: "hit")
    #expect(jumped.model.pickUp == nil)
  }

  @Test func dismissingTheOfferLeavesThePage() async {
    let reader = await offeredReader()
    reader.model.dismissPickUp()
    #expect(reader.model.pickUp == nil)
    #expect(reader.audio.offerRequests.isEmpty)
  }
}

extension ReaderModelPickUpOfferTests {
  /// Asked for from the player, Read from here goes where the audio is, behind the page or not.
  @Test func thePlayersReadFromHereStillLandsBehindThePage() async {
    let reader = await PickUpReader(transcriber: narrating(scenario))
    reader.renderer.firstVisibleText = BookTextLocation(elementID: "e50")

    reader.model.readFromHere(ReaderPickUpRequest(source: scenario.source, playhead: 1_000))
    await reader.settle()

    #expect(reader.model.pickUp == nil)
    #expect(reader.renderer.goToTextElementIDs == ["e41"])
  }
}

/// Jump on item detail's read offer: the reader opens and goes straight
/// to the audio's place, with no banner first.
extension ReaderModelPickUpOfferTests {
  private func jumpedReader(
    asset: LookBackModel.AssetState = .installed, restoringTo restoreTarget: ReaderRestoreTarget? = nil
  ) async -> PickUpReader {
    let scenario = scenario
    return await PickUpReader(
      transcriber: narrating(scenario), asset: asset, goesToAudio: true, restoringTo: restoreTarget
    ) {
      $0.offerRequest = ReaderPickUpRequest(source: scenario.source, playhead: 1_000)
    }
  }

  @Test func jumpingFromItemDetailLandsOnTheAudiosPlace() async {
    let reader = await jumpedReader()
    await reader.settle()

    #expect(reader.audio.offerRequests == ["book-1"])
    #expect(reader.model.pickUp == nil)
    #expect(reader.renderer.goToTextElementIDs == ["e41"])
  }

  /// Opening saves nothing, but the jump is the reader's own.
  @Test func thePlaceJumpedToIsSaved() async {
    let reader = await jumpedReader(restoringTo: .totalProgression(0.1))
    await reader.settle()
    let landed = ReadingPosition(href: "chapter-4", progression: 0.4, totalProgression: 0.4)
    await reader.read(at: landed)
    await reader.model.close()

    #expect(await reader.progress.writtenPositions == [landed])
  }

  /// The decision was taken on item detail, so the open does not ask again.
  @Test func jumpingFromItemDetailNeverShowsTheBanner() async {
    let scenario = scenario
    let reader = await PickUpReader(
      transcriber: narrating(scenario), asset: .downloadable, mayOfferPickUp: true,
      goesToAudio: true
    ) {
      $0.offerInputs = Self.listenedLast
      $0.offerRequest = ReaderPickUpRequest(source: scenario.source, playhead: 1_000)
    }
    await reader.settle()

    #expect(reader.model.pickUp == .needsAsset)
    #expect(reader.audio.offerRequests.isEmpty)
  }

  @Test func jumpingWithoutTheSpeechModelOffersItFirst() async {
    let reader = await jumpedReader(asset: .downloadable)
    await reader.settle()
    #expect(reader.model.pickUp == .needsAsset)

    reader.model.installPickUpAsset()
    await reader.settle()
    await reader.settle()
    #expect(reader.renderer.goToTextElementIDs == ["e41"])
  }
}
