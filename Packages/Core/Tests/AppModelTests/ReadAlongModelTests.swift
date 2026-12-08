import AdSkip
import Foundation
import ReaderCore
import TestSupport
import Testing

@testable import AppModel

/// `ReadAlongModel`: following the playhead in bursts, the highlight and page moves it makes, and
/// every way following pauses or stops.
@MainActor
@Suite struct ReadAlongModelTests {
  // MARK: Following

  @Test func itFollowsThePlayheadAndMovesToTheSpokenSentence() async {
    let harness = ReadAlongHarness(playhead: 100)

    await harness.following()

    // 100 s is word 250, ten words into element 4.
    #expect(harness.model.target == "e4.s0")
    #expect(harness.renderer.currentReadAlongHighlight == "e4.s0")
    #expect(harness.renderer.goToReadAlongTargets == ["e4.s0"])
    #expect(harness.transcriber.windows == [TimeSpan(start: 100, end: 160)])
    #expect(harness.log.all == ["yield"])
  }

  @Test func theHighlightMovesWithThePlayheadAndThePageOnlyWhenItIsOffScreen() async {
    let harness = ReadAlongHarness(playhead: 100)
    await harness.following()
    harness.renderer.onScreenReadAlongTargets = ["e4.s1"]

    harness.playback.currentTime = 112
    await harness.tick(until: { harness.model.target == "e4.s1" })

    #expect(harness.renderer.currentReadAlongHighlight == "e4.s1")
    #expect(harness.renderer.goToReadAlongTargets == ["e4.s0"])
  }

  @Test func aSentenceRunningOntoTheNextPageTurnsItWhenTheVoiceGetsThere() async {
    let harness = ReadAlongHarness(playhead: 100)
    // e4.s0 is words 240..<270; half of it is on this page.
    harness.renderer.readAlongVisibility["e4.s0"] = .runsOn(shown: 0.5)

    // 100 s is word 250, a third of the way through.
    await harness.following()
    #expect(harness.renderer.readAlongPageTurns == 0)
    #expect(harness.renderer.goToReadAlongTargets.isEmpty)

    // 106 s is word 265, past the half on this page.
    harness.playback.currentTime = 106
    await harness.tick(until: { harness.renderer.readAlongPageTurns == 1 })

    #expect(harness.model.target == "e4.s0")
    #expect(harness.renderer.goToReadAlongTargets.isEmpty)
  }

  @Test func aRunOnPageTurnsOnlyOnce() async {
    let harness = ReadAlongHarness(playhead: 106)
    harness.renderer.readAlongVisibility["e4.s0"] = .runsOn(shown: 0.5)
    await harness.following()
    await harness.tick(until: { harness.renderer.readAlongPageTurns == 1 })

    harness.playback.currentTime = 107
    await harness.settle()

    #expect(harness.renderer.readAlongPageTurns == 1)
  }

  @Test func aPausedFollowDoesNotTurnARunOnPage() async {
    let harness = ReadAlongHarness(playhead: 100)
    harness.renderer.readAlongVisibility["e4.s0"] = .runsOn(shown: 0.5)
    await harness.following()
    harness.model.userMoved()

    harness.playback.currentTime = 106
    await harness.settle()

    #expect(harness.renderer.readAlongPageTurns == 0)
  }

  @Test func anElementWhoseSentencesDisagreeIsHighlightedWhole() async {
    let harness = ReadAlongHarness(playhead: 100)
    harness.renderer.readAlongSentences["e4"] = [BookTextSentence(id: "e4.s0", text: "too short")]

    await harness.following()

    #expect(harness.model.target == "e4")
  }

  @Test func aPlayingBookRefillsAheadWithFiveWindows() async {
    let harness = ReadAlongHarness(playhead: 100)
    await harness.following()

    harness.playback.currentTime = 101
    await harness.tick(until: { harness.transcriber.windows.count == 2 })

    #expect(harness.transcriber.windows.last == TimeSpan(start: 160, end: 460))
  }

  @Test func pausedAudioPlansNothingFurther() async {
    let harness = ReadAlongHarness(playhead: 100)
    harness.playback.playing = false
    await harness.following()

    harness.playback.currentTime = 101
    await harness.settle()

    #expect(harness.transcriber.windows.count == 1)
    #expect(harness.model.status == .following)
  }

  @Test func aSeekOutsideWhatIsPlacedStartsAgainWithOneWindowThere() async {
    let harness = ReadAlongHarness(playhead: 100)
    await harness.following()

    harness.playback.currentTime = 1_000
    await harness.tick(until: { harness.transcriber.windows.count == 2 })

    #expect(harness.transcriber.windows.last == TimeSpan(start: 1_000, end: 1_060))
    await harness.tick(until: { harness.model.target == "e41.s0" || harness.model.target == "e41" })
  }

  @Test func atTwiceTheSpeedEachWindowCoversTwoMinutesOfBook() async {
    let harness = ReadAlongHarness(playhead: 100)
    harness.playback.currentRate = 2

    await harness.following()

    #expect(harness.transcriber.windows == [TimeSpan(start: 100, end: 220)])
  }

  // MARK: Pausing and resuming

  @Test func aMoveThePageReportsPausesFollowingAndResumeReturns() async {
    let harness = ReadAlongHarness(playhead: 100)
    await harness.following()

    harness.renderer.simulateReadAlongUserMove()
    await waitUntil { harness.model.status == .pausedByUser }
    harness.playback.currentTime = 112
    await harness.tick(until: { harness.model.target == "e4.s1" })
    #expect(harness.renderer.goToReadAlongTargets == ["e4.s0"])

    harness.model.resumeFollowing()
    await harness.tick(until: { harness.renderer.goToReadAlongTargets == ["e4.s0", "e4.s1"] })
    #expect(harness.model.status == .following)
  }

  @Test func aUserMoveBeforeTheFirstMatchDoesNotPause() async {
    let harness = ReadAlongHarness(playhead: 100)
    harness.model.follow()

    harness.model.userMoved()

    #expect(harness.model.status == .starting)
  }

  // MARK: Stopping

  @Test func anotherBookInThePlayerStopsFollowing() async {
    let harness = ReadAlongHarness(playhead: 100)
    await harness.following()

    harness.playback.loaded = LookBackSource(itemID: "other", tracks: [], chapters: [])
    await harness.tick(until: { harness.model.status == .audioChanged })

    await waitUntil { harness.renderer.readAlongHighlights.last == .some(nil) }
    await waitUntil { harness.log.all == ["yield", "resume"] }
  }

  @Test func closingStopsFollowingClearsTheHighlightAndResumesTranscriptsOnce() async {
    let harness = ReadAlongHarness(playhead: 100)
    await harness.following()

    harness.model.stop()
    harness.model.end()

    #expect(harness.model.status == nil)
    await waitUntil { harness.log.all == ["yield", "resume"] }
    #expect(harness.renderer.currentReadAlongHighlight == nil)
  }

  @Test func leavingTheForegroundStopsAndReturningStartsAgainAtThePlayhead() async {
    let harness = ReadAlongHarness(playhead: 100)
    await harness.following()

    harness.model.setForeground(false)
    await waitUntil { harness.log.all == ["yield", "resume"] }
    harness.playback.currentTime = 400
    harness.model.setForeground(true)
    await harness.tick(until: { harness.transcriber.windows.count == 2 })

    #expect(harness.transcriber.windows.last == TimeSpan(start: 400, end: 460))
    await waitUntil { harness.log.all == ["yield", "resume", "yield"] }
  }

  @Test func aSeriousThermalStateStopsFollowing() async {
    let harness = ReadAlongHarness(playhead: 100, isTooHot: { true })

    harness.model.follow()
    await harness.tick(until: { harness.model.status == .tooHot })

    #expect(harness.transcriber.windows.isEmpty)
    await waitUntil { harness.log.all == ["yield", "resume"] }
  }

  @Test func aBookThatNeverMatchesIsNotFound() async {
    let other = SyntheticBook(seed: 99, wordCount: 6_000)
    let harness = ReadAlongHarness(words: other.words, playhead: 100)

    harness.model.follow()
    await harness.settle()
    harness.playback.currentTime = 101
    await harness.tick(until: { harness.model.status == .notFound })

    #expect(harness.model.target == nil)
  }

  @Test func threeMissesInARowAfterMatchingLoseThePlace() async {
    let scenario = PickUpScenario()
    let other = SyntheticBook(seed: 99, wordCount: 6_000)
    let transcriber = LookBackCoordinatorTests.ScriptedTranscriber { _, window in
      window.start < 160
        ? scenario.narration(window) : scenario.narration(window, of: other.words)
    }
    let harness = ReadAlongHarness(scenario: scenario, playhead: 100, transcriber: transcriber)
    await harness.following()

    harness.playback.currentTime = 101
    await harness.tick(until: { harness.model.status == .lost })
    #expect(harness.model.target == nil)
    await waitUntil { harness.renderer.readAlongHighlights.last == .some(nil) }

    harness.model.follow()
    #expect(harness.model.status == .starting)
    await harness.tick(until: { harness.model.status == .following })
  }
}
