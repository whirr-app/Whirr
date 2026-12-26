import AdSkip
import Foundation
import ReaderCore
import TestSupport
import Testing

@testable import AppModel

/// Read Along started from the reader and from the player, and the reader's own moves and exits
/// reaching it.
@MainActor
@Suite struct ReaderModelReadAlongTests {
  let scenario = PickUpScenario()

  private func playing(at time: Double) -> FakeReadAlongPlayback {
    let playback = FakeReadAlongPlayback(source: scenario.source)
    playback.currentTime = time
    return playback
  }

  private func tick(
    _ playback: FakeReadAlongPlayback, until condition: () -> Bool,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async {
    await waitUntil(sourceLocation: sourceLocation) {
      playback.tick()
      return condition()
    }
  }

  /// The audio need not be on the phone.
  @Test func itIsOfferedWithARecogniserToFollowItWhetherOrNotTheAudioIsOnThePhone() async {
    let without = await PickUpReader(transcriber: narrating(scenario))
    #expect(without.model.canListenFromHere)
    #expect(without.model.canReadAlong == false)

    let notDownloaded = await PickUpReader(
      transcriber: narrating(scenario), readAlong: playing(at: 0)
    ) { $0.isDownloaded = false }
    #expect(notDownloaded.model.canReadAlong)

    let offered = await PickUpReader(transcriber: narrating(scenario), readAlong: playing(at: 0))
    #expect(offered.model.canReadAlong)
  }

  @Test func aPlayingBookIsFollowedFromItsPlayheadWithoutPlayingOrClosing() async {
    let playback = playing(at: 100)
    let reader = await PickUpReader(transcriber: narrating(scenario), readAlong: playback)

    reader.model.startReadAlong()
    await reader.settle()
    await tick(playback, until: { reader.model.readAlong?.status == .following })

    #expect(reader.audio.loadRequests.isEmpty)
    #expect(reader.audio.plays.isEmpty)
    #expect(reader.model.didStartListening == false)
    #expect(reader.model.pickUp == nil)
    #expect(reader.renderer.goToReadAlongTargets == ["e4"])
  }

  /// A paused book starts where the reader is, not where the audio last stopped.
  @Test func aPausedBookIsFoundAtThePageThenPlayedAndFollowed() async {
    let playback = playing(at: 100)
    playback.playing = false
    let reader = await PickUpReader(transcriber: narrating(scenario), readAlong: playback)
    reader.renderer.firstVisibleText = BookTextLocation(elementID: "e50")

    reader.model.startReadAlong()
    await reader.settle()

    // Book word 3,000 is spoken at 1,200 s.
    #expect(reader.audio.plays.count == 1)
    let time = reader.audio.plays.first?.time ?? 0
    #expect(abs(time - 1_200) < 0.5)
    #expect(reader.model.didStartListening == false)
    playback.playing = true
    playback.currentTime = time
    await tick(playback, until: { reader.model.readAlong?.status == .following })
    #expect(reader.renderer.currentReadAlongHighlight == "e50")
  }

  @Test func thePlayersReadAlongFollowsAPausedBookFromItsPlayhead() async {
    let playback = playing(at: 100)
    playback.playing = false
    let reader = await PickUpReader(
      transcriber: narrating(scenario), readAlong: playback, followsAudio: true)
    await reader.settle()

    await tick(playback, until: { reader.model.readAlong?.status == .following })
    #expect(reader.audio.plays.isEmpty)
  }

  @Test func aBookNotLoadedIsFoundAtThePageThenPlayedAndFollowed() async {
    let playback = FakeReadAlongPlayback(source: nil)
    let reader = await PickUpReader(transcriber: narrating(scenario), readAlong: playback)
    reader.renderer.firstVisibleText = BookTextLocation(elementID: "e50")

    reader.model.startReadAlong()
    await reader.settle()

    // Book word 3,000 is spoken at 1,200 s.
    #expect(reader.audio.plays.count == 1)
    let time = reader.audio.plays.first?.time ?? 0
    #expect(abs(time - 1_200) < 0.5)
    #expect(reader.model.didStartListening == false)
    #expect(reader.model.pickUp == nil)
    playback.loaded = scenario.source
    playback.currentTime = time
    await tick(playback, until: { reader.model.readAlong?.status == .following })
    #expect(reader.renderer.currentReadAlongHighlight == "e50")
  }

  @Test func theReadAlongFromThePlayerOpensFollowingWithNoReturnPoint() async {
    let playback = playing(at: 100)
    let reader = await PickUpReader(
      transcriber: narrating(scenario), readAlong: playback, followsAudio: true)
    await reader.settle()

    await tick(playback, until: { reader.model.readAlong?.status == .following })
    #expect(reader.model.returnPoint == nil)
    #expect(reader.audio.plays.isEmpty)
  }

  /// The player's Read Along opens at the saved page. That is saved only once it moves on from there.
  @Test(arguments: [LookBackModel.AssetState.downloadable, .installed])
  func thePlayersReadAlongSavesAPageOnlyOnceItFollows(_ asset: LookBackModel.AssetState) async {
    let playback = playing(at: 100)
    let reader = await PickUpReader(
      transcriber: narrating(scenario), asset: asset, readAlong: playback, followsAudio: true,
      restoringTo: .totalProgression(0.4))
    await reader.settle()
    let page = ReadingPosition(href: "chapter-4", progression: 0.4, totalProgression: 0.41)
    let follows = asset == .installed
    if follows {
      await tick(playback, until: { reader.model.readAlong?.status == .following })
    } else {
      #expect(reader.model.pickUp == .needsAsset)
    }
    await reader.read(at: page)
    await reader.model.close()
    #expect(await reader.progress.writtenPositions == (follows ? [page] : []))
  }

  @Test func aPageTurnPausesFollowingButATapThatOnlyHidesTheChromeDoesNot() async {
    let playback = playing(at: 100)
    let reader = await PickUpReader(transcriber: narrating(scenario), readAlong: playback)
    reader.model.startReadAlong()
    await reader.settle()
    await tick(playback, until: { reader.model.readAlong?.status == .following })

    // The chrome shows on open, so the first tap only hides it.
    #expect(reader.model.isChromeVisible)
    await reader.model.turnPage(fromTap: .right)
    #expect(reader.model.readAlong?.status == .following)

    await reader.model.turnPage(fromTap: .right)
    #expect(reader.model.readAlong?.status == .pausedByUser)
  }

  @Test func aSwipeAlsoPausesFollowing() async {
    let playback = playing(at: 100)
    let reader = await PickUpReader(transcriber: narrating(scenario), readAlong: playback)
    reader.model.startReadAlong()
    await reader.settle()
    await tick(playback, until: { reader.model.readAlong?.status == .following })

    reader.model.pageSwiped()

    #expect(reader.model.readAlong?.status == .pausedByUser)
  }

  @Test func closingTheReaderEndsFollowing() async {
    let playback = playing(at: 100)
    let reader = await PickUpReader(transcriber: narrating(scenario), readAlong: playback)
    reader.model.startReadAlong()
    await reader.settle()
    let readAlong = reader.model.readAlong
    await tick(playback, until: { readAlong?.status == .following })

    await reader.model.close()

    #expect(readAlong?.status == nil)
    #expect(reader.model.readAlong == nil)
  }

  @Test func backgroundDuringTextExtractionDefersFollowingUntilForeground() async throws {
    let transcriber = narrating(scenario)
    let playback = playing(at: 100)
    let reader = await PickUpReader(transcriber: transcriber, readAlong: playback)
    reader.renderer.holdsTextElements = true
    reader.model.startReadAlong()
    await waitUntil { reader.renderer.textElementReadCount == 1 }

    reader.lifecycle.simulateBackground()
    await waitUntil { reader.model.isInBackground }
    reader.renderer.releaseTextElements()
    await reader.settle()

    let follower = try #require(reader.model.readAlong)
    #expect(follower.loopTask == nil)
    #expect(transcriber.windows.isEmpty)

    playback.currentTime = 400
    reader.lifecycle.simulateForeground()
    await tick(playback, until: { follower.status == .following })
    #expect(transcriber.windows == [TimeSpan(start: 400, end: 460)])
    await reader.model.close()
  }

  @Test func stoppingDeferredReadAlongPreventsStartupOnForeground() async throws {
    let reader = await PickUpReader(transcriber: narrating(scenario), readAlong: playing(at: 100))
    reader.renderer.holdsTextElements = true
    reader.model.startReadAlong()
    await waitUntil { reader.renderer.textElementReadCount == 1 }

    reader.lifecycle.simulateBackground()
    await waitUntil { reader.model.isInBackground }
    reader.renderer.releaseTextElements()
    await reader.settle()

    let follower = try #require(reader.model.readAlong)
    try #require(follower.resumesInForeground)
    follower.stop()
    reader.lifecycle.simulateForeground()
    await waitUntil { reader.model.isInBackground == false }

    #expect(follower.status == nil)
    #expect(follower.loopTask == nil)
    await reader.model.close()
  }

  @Test func theAppLeavingTheForegroundStopsFollowingAndReturningRestartsIt() async {
    let transcriber = narrating(scenario)
    let playback = playing(at: 100)
    let reader = await PickUpReader(transcriber: transcriber, readAlong: playback)
    reader.model.startReadAlong()
    await reader.settle()
    await tick(playback, until: { reader.model.readAlong?.status == .following })

    reader.lifecycle.simulateBackground()
    await waitUntil { reader.model.readAlong?.resumesInForeground == true }
    playback.currentTime = 400
    reader.lifecycle.simulateForeground()

    await tick(playback, until: { transcriber.windows.count == 2 })
    #expect(transcriber.windows.last == TimeSpan(start: 400, end: 460))
  }
}
