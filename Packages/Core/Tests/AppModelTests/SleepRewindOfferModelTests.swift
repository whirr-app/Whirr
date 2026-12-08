import Foundation
import Persistence
import PlayerCore
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SleepRewindOfferModelTests {

  // MARK: - Arming

  @Test func aStretchOfTenMinutesAcrossBreaksArmsTheBook() {
    let harness = Harness()
    harness.play(minutes: 6, from: 0)
    harness.trace(.seeking, position: 2_000, delta: 0)
    harness.play(minutes: 4, from: 2_000)
    harness.trace(.paused, position: 2_240, delta: 0)

    #expect(harness.preferences.candidate?.itemID == "book")
  }

  @Test func aStretchUnderTenMinutesDoesNotArm() {
    let harness = Harness()
    harness.play(minutes: 9, from: 0)
    harness.trace(.paused, position: 540, delta: 0)

    #expect(harness.preferences.candidate == nil)
  }

  @Test func aStalledStreamedBookStillArmsAsOneStretch() {
    let harness = Harness()
    harness.play(minutes: 6, from: 0)
    harness.trace(.stalled, position: 360, delta: 0)
    harness.clock.advance(120)
    harness.play(minutes: 5, from: 360)
    harness.trace(.paused, position: 660, delta: 0, sleepTimerExpired: true)

    #expect(harness.preferences.candidate?.itemID == "book")
  }

  @Test func nothingIsRecordedOrArmedWithTheSettingOff() async {
    let harness = Harness(enabled: false)
    harness.play(minutes: 20, from: 0)
    harness.trace(.paused, position: 1_200, delta: 0)
    await harness.model.settleRecording()

    #expect(harness.preferences.candidate == nil)
    #expect(await harness.store.all().isEmpty)
  }

  @Test func playingRecordsTheTrace() async {
    let harness = Harness()
    harness.play(minutes: 1, from: 0)
    harness.trace(.paused, position: 60, delta: 0)
    await harness.model.settleRecording()

    let samples = await harness.store.all()
    // Opened at 2 s, sampled at 17, 32 and 47 s, closed at the pause.
    #expect(samples.count == 5)
    #expect(samples.last?.closing == .stop)
  }

  // MARK: - Checking

  @Test func aCheckWaitsHalfAnHourAfterTheStretchStopped() async {
    let harness = Harness()
    await harness.restore(position: Self.endPosition)
    await harness.armWithNight()

    harness.clock.set(Self.closedAt.addingTimeInterval(29 * 60))
    #expect(harness.model.playerOpened(itemID: "book") == false)
    harness.clock.set(Self.closedAt.addingTimeInterval(31 * 60))
    #expect(harness.model.playerOpened(itemID: "book"))
  }

  @Test func aColdLaunchedRestoredBookIsOfferedFromItsBookmark() async throws {
    let harness = Harness()
    await harness.restore(position: Self.endPosition)
    await harness.armWithNight()
    harness.clock.set(Self.closedAt.addingTimeInterval(8 * 60 * 60))

    #expect(harness.model.playerOpened(itemID: "book"))
    #expect(harness.model.lookBackTipGate(for: "book") == .held)
    await harness.model.check(itemID: "book")

    let offer = try #require(harness.model.offer)
    #expect(offer.onset == Self.onset)
    #expect(abs(offer.position - (Self.startPosition + 28 * 60)) < 0.001)
    #expect(harness.model.lookBackTipGate(for: "book") == .held)
    let window = try #require(await harness.sleep.windows.first)
    #expect(window.start == Self.t0)
    #expect(window.end == Self.closedAt.addingTimeInterval(60 * 60))
  }

  @Test func aLoadedBookIsOfferedFromItsLivePlayhead() async throws {
    let harness = Harness()
    await harness.load(position: Self.endPosition)
    await harness.armWithNight()
    harness.clock.set(Self.closedAt.addingTimeInterval(8 * 60 * 60))

    #expect(harness.model.playerOpened(itemID: "book"))
    await harness.model.check(itemID: "book")

    #expect(harness.model.offer != nil)
  }

  @Test func aBookThatMovedOnAnotherDeviceIsNotOffered() async {
    let harness = Harness()
    await harness.restore(position: Self.endPosition + 600)
    await harness.armWithNight()
    harness.clock.set(Self.closedAt.addingTimeInterval(8 * 60 * 60))

    harness.model.playerOpened(itemID: "book")
    await harness.model.check(itemID: "book")

    #expect(harness.model.offer == nil)
    #expect(harness.model.lookBackTipGate(for: "book") == .open)
  }

  @Test func anEmptyReadKeepsTheCandidateForALaterOpen() async {
    let harness = Harness()
    await harness.restore(position: Self.endPosition)
    await harness.armWithNight(sleep: [])
    harness.clock.set(Self.closedAt.addingTimeInterval(60 * 60))

    harness.model.playerOpened(itemID: "book")
    await harness.model.check(itemID: "book")
    #expect(harness.model.offer == nil)
    #expect(harness.model.lookBackTipGate(for: "book") == .open)
    #expect(harness.preferences.candidate != nil)

    await harness.sleep.set([Self.asleep])
    harness.model.playerOpened(itemID: "book")
    await harness.model.check(itemID: "book")
    #expect(harness.model.offer != nil)
  }

  @Test func aCheckSurvivesTicksWhileHealthIsRead() async throws {
    let harness = Harness()
    await harness.restore(position: Self.endPosition)
    await harness.armWithNight()
    harness.clock.set(Self.closedAt.addingTimeInterval(8 * 60 * 60))
    harness.sleep.reads.hold()

    harness.model.playerOpened(itemID: "book")
    let check = Task { await harness.model.check(itemID: "book") }
    await harness.sleep.reads.waitUntilParked()
    harness.trace(.playing, position: Self.endPosition + 2, delta: 2)
    harness.sleep.reads.release(())
    await check.value

    #expect(harness.model.offer != nil)
  }

  @Test func anotherBooksOpenChecksNothing() async {
    let harness = Harness()
    await harness.restore(position: Self.endPosition)
    await harness.armWithNight()
    harness.clock.set(Self.closedAt.addingTimeInterval(60 * 60))

    #expect(harness.model.playerOpened(itemID: "other") == false)
    #expect(harness.model.lookBackTipGate(for: "other") == .open)
  }

  // MARK: - Retiring

  @Test func aMorningPlayKeepsTheCandidateForTenMinutesOfListening() async throws {
    let harness = Harness()
    await harness.restore(position: Self.endPosition)
    await harness.armWithNight()
    harness.clock.set(Self.closedAt.addingTimeInterval(60 * 60))

    harness.trace(.playing, position: Self.endPosition + 2, delta: 2)
    let kept = try #require(harness.preferences.candidate)
    #expect(kept.resumedFrom == Self.endPosition + 2)
    #expect(kept.listenedSince == 2)

    harness.play(minutes: 9, from: Self.endPosition + 2)
    #expect(harness.preferences.candidate?.resumedFrom == Self.endPosition + 2)
    harness.trace(.playing, position: Self.endPosition + 2 + 9 * 60 + 2, delta: 2)
    harness.play(minutes: 1, from: Self.endPosition + 2 + 9 * 60 + 2)

    #expect(harness.preferences.candidate == nil)
    #expect(harness.model.playerOpened(itemID: "book") == false)
  }

  @Test func anotherItemPlayingRetiresTheCandidate() async {
    let harness = Harness()
    await harness.armWithNight()

    harness.trace(.playing, position: 10, delta: 2, item: "other")

    #expect(harness.preferences.candidate == nil)
  }

  @Test func theCandidateLapsesAfterEighteenHours() async {
    let harness = Harness()
    await harness.restore(position: Self.endPosition)
    await harness.armWithNight()
    harness.clock.set(Self.closedAt.addingTimeInterval(18 * 60 * 60 + 1))

    #expect(harness.model.playerOpened(itemID: "book") == false)
    #expect(harness.preferences.candidate == nil)
  }

  @Test func notNowRetiresTheCandidateAndReleasesTheTip() async {
    let harness = Harness()
    await harness.offered()

    harness.model.dismiss()

    #expect(harness.model.offer == nil)
    #expect(harness.preferences.candidate == nil)
    #expect(harness.model.lookBackTipGate(for: "book") == .open)
  }

  @Test func acceptingARestoredBookLoadsItThenPlaysFromTheTarget() async throws {
    let harness = Harness()
    await harness.offered()
    let target = try #require(harness.model.offer).position
    harness.playback.sync.stubStartSession(
      .success(PlaybackFixture.prepared(itemID: "book", duration: 20_000, source: .streaming)))

    await harness.model.accept()

    #expect(harness.playback.model.isLoaded(itemID: "book", episodeID: nil))
    #expect(
      Array(harness.playback.player.intents.suffix(2)) == [.seek(toGlobalOffset: target), .play])
    #expect(harness.preferences.candidate == nil)
    #expect(harness.model.offer == nil)
    #expect(harness.model.lookBackTipGate(for: "book") == .consumed)
  }

  @Test func theConsumedTipGateLastsForOneConsumption() async {
    let harness = Harness()
    await harness.offered()
    harness.playback.sync.stubStartSession(
      .success(PlaybackFixture.prepared(itemID: "book", duration: 20_000, source: .streaming)))
    await harness.model.accept()

    harness.model.lookBackTipConsumed(itemID: "book")

    #expect(harness.model.lookBackTipGate(for: "book") == .open)
  }

  // MARK: - Late sleep data

  @Test func sleepDataArrivingMidPlayOffersFromTheLivePlayhead() async throws {
    let harness = Harness()
    await harness.load(position: Self.endPosition)
    await harness.armWithNight(sleep: [])
    harness.clock.set(Self.closedAt.addingTimeInterval(6 * 60 * 60))

    // The morning open finds nothing yet; the listener presses play anyway.
    harness.model.playerOpened(itemID: "book")
    await harness.model.check(itemID: "book")
    #expect(harness.model.offer == nil)
    await harness.playLoaded(seconds: 180, from: Self.endPosition)
    #expect(harness.preferences.candidate != nil)

    // The Watch syncs.
    await harness.sleep.set([Self.asleep])
    harness.sleep.announceChange()
    await waitUntil { harness.model.offer != nil }

    let offer = try #require(harness.model.offer)
    #expect(abs(offer.position - (Self.startPosition + 28 * 60)) < 0.001)
    #expect(abs(offer.skippedBack - (Self.endPosition + 180 - offer.position)) < 0.001)

    // The banner is not cleared by the playing ticks that follow.
    await harness.playLoaded(seconds: 20, from: Self.endPosition + 180)
    #expect(harness.model.offer != nil)
  }

  @Test func aMorningResumeFromElsewhereIsNotOffered() async {
    let harness = Harness()
    await harness.load(position: Self.endPosition)
    await harness.armWithNight(sleep: [])
    harness.clock.set(Self.closedAt.addingTimeInterval(6 * 60 * 60))

    // Scrubbed back a quarter of an hour by hand, then played.
    await harness.playLoaded(seconds: 30, from: Self.endPosition - 900)
    await harness.sleep.set([Self.asleep])
    harness.model.playerOpened(itemID: "book")
    await harness.model.check(itemID: "book")

    #expect(harness.model.offer == nil)
  }

  @Test func aHealthChangeChecksADueCandidateWithoutAnOpen() async {
    let harness = Harness()
    await harness.restore(position: Self.endPosition)
    await harness.armWithNight(sleep: [])
    harness.clock.set(Self.closedAt.addingTimeInterval(60 * 60))
    #expect(harness.sleep.observations == 1)

    await harness.sleep.set([Self.asleep])
    harness.sleep.announceChange()

    await waitUntil { harness.model.offer != nil }
    #expect(harness.model.offer?.itemID == "book")
  }

  @Test func healthIsObservedOnlyWhileTheSettingIsOn() async {
    let harness = Harness(enabled: false)
    await harness.model.settleRecording()
    #expect(harness.sleep.observations == 0)

    await harness.model.setEnabled(true)

    #expect(harness.sleep.observations == 1)
  }

  @Test func anEndedHealthObservationReopensWhenTheAppComesBack() async {
    let harness = Harness()
    await harness.restore(position: Self.endPosition)
    await harness.armWithNight(sleep: [])
    harness.clock.set(Self.closedAt.addingTimeInterval(60 * 60))

    harness.sleep.endObservation()
    await waitUntil { harness.model.isObservingSleepData == false }
    harness.model.resumeObservingSleepData()

    #expect(harness.sleep.observations == 2)
    await harness.sleep.set([Self.asleep])
    harness.sleep.announceChange()
    await waitUntil { harness.model.offer != nil }
    #expect(harness.model.offer?.itemID == "book")
  }

  @Test func aLiveHealthObservationIsNotReopened() async {
    let harness = Harness()

    harness.model.resumeObservingSleepData()

    #expect(harness.sleep.observations == 1)
  }

  @Test func healthIsNotReopenedWithTheSettingOff() async {
    let harness = Harness(enabled: false)

    harness.model.resumeObservingSleepData()

    #expect(harness.sleep.observations == 0)
  }

  @Test func turningTheSettingOffAndOnQuicklyKeepsTheNewObservation() async {
    let harness = Harness()
    await harness.model.setEnabled(false)
    await harness.model.setEnabled(true)
    await harness.model.settleRecording()
    await Task.yield()

    #expect(harness.model.isObservingSleepData)
    harness.model.resumeObservingSleepData()
    #expect(harness.sleep.observations == 2)
  }

  @Test func aCandidateStoredByTheLastBuildDecodes() throws {
    let json = Data(#"{"itemID":"book","closedAt":0}"#.utf8)

    let candidate = try JSONDecoder().decode(SleepRewindCandidate.self, from: json)

    #expect(candidate.itemID == "book")
    #expect(candidate.resumedFrom == nil)
    #expect(candidate.listenedSince == 0)
  }

  // MARK: - Slept-through window

  @Test func theWindowIsNilWithoutAnOffer() async {
    let harness = Harness()
    #expect(harness.model.sleptThroughWindow == nil)

    await harness.restore(position: Self.endPosition)
    await harness.armWithNight()
    #expect(harness.model.sleptThroughWindow == nil)
  }

  @Test func anOfferCarriesTheWindowAroundItsOnset() async throws {
    let harness = Harness()
    await harness.offered()

    let window = try #require(harness.model.sleptThroughWindow)
    #expect(window.itemID == "book")
    #expect(window.onset == Self.onset)
    #expect(abs(window.onsetPosition - (Self.startPosition + 30 * 60)) < 0.001)
    #expect(window.landing == harness.model.offer?.position)
    #expect(abs(window.end - (window.onsetPosition + SleptThroughWindow.after)) < 0.001)
    #expect(window.laterLimit == Self.endPosition)
    let clock = try #require(window.clockTime(at: window.onsetPosition))
    #expect(abs(clock.timeIntervalSince(Self.onset)) < 0.001)
  }

  enum Clearing: CaseIterable { case accept, dismiss, tenMinutesOfListening, turnedOff }

  @Test(arguments: Clearing.allCases)
  func theWindowClearsWithTheOfferButOneTakenStands(_ clearing: Clearing) async throws {
    let harness = Harness()
    await harness.offered()
    let taken = try #require(harness.model.sleptThroughWindow)

    switch clearing {
    case .accept:
      harness.playback.sync.stubStartSession(
        .success(PlaybackFixture.prepared(itemID: "book", duration: 20_000, source: .streaming)))
      await harness.model.accept()
    case .dismiss:
      harness.model.dismiss()
    case .tenMinutesOfListening:
      harness.play(minutes: 10, from: Self.endPosition)
    case .turnedOff:
      await harness.model.setEnabled(false)
    }

    #expect(harness.model.offer == nil)
    #expect(harness.model.sleptThroughWindow == nil)
    #expect(taken.clockTime(at: taken.onsetPosition) != nil)
    #expect(taken.end > taken.landing)
  }

  @Test func acceptingFromAGivenPositionLoadsTheBookThenPlaysFromExactlyThere() async {
    let harness = Harness()
    await harness.offered()
    harness.playback.sync.stubStartSession(
      .success(PlaybackFixture.prepared(itemID: "book", duration: 20_000, source: .streaming)))

    await harness.model.accept(from: 2_543.5)

    #expect(harness.playback.model.isLoaded(itemID: "book", episodeID: nil))
    #expect(
      Array(harness.playback.player.intents.suffix(2)) == [.seek(toGlobalOffset: 2_543.5), .play])
    #expect(harness.model.offer == nil)
    #expect(harness.preferences.candidate == nil)
    #expect(harness.model.lookBackTipGate(for: "book") == .consumed)
  }

  @Test func theSleptThroughSheetHoldsTheTipThroughARetire() async {
    let harness = Harness()
    await harness.offered()
    harness.model.sleptThroughSheetItemID = "book"

    // Another item played from the lock screen with the sheet up.
    harness.trace(.playing, position: 10, delta: 2, item: "other")

    #expect(harness.model.offer == nil)
    #expect(harness.model.lookBackTipGate(for: "book") == .held)
    #expect(harness.model.lookBackTipGate(for: "other") == .open)
    harness.model.sleptThroughSheetItemID = nil
    #expect(harness.model.lookBackTipGate(for: "book") == .open)
  }

  // MARK: - Overlapping checks (revision 6)

  @Test func aSecondCheckWhileOneReadsKeepsTheTipHeldAndReadsOnce() async {
    let harness = Harness()
    await harness.restore(position: Self.endPosition)
    await harness.armWithNight()
    harness.clock.set(Self.closedAt.addingTimeInterval(60 * 60))
    harness.sleep.reads.hold()

    harness.model.playerOpened(itemID: "book")
    let first = Task { await harness.model.check(itemID: "book") }
    await harness.sleep.reads.waitUntilParked()
    await harness.model.check(itemID: "book")
    #expect(harness.model.lookBackTipGate(for: "book") == .held)

    harness.sleep.reads.release(())
    await first.value
    #expect(harness.model.offer != nil)
    #expect(await harness.sleep.windows.count == 1)
  }

  @Test func aForegroundCheckInFlightThenAnOpenHoldsTheTipUntilItSettles() async {
    let harness = Harness()
    await harness.restore(position: Self.endPosition)
    await harness.armWithNight(sleep: [])
    harness.clock.set(Self.closedAt.addingTimeInterval(60 * 60))
    harness.sleep.reads.hold()

    let foreground = Task { await harness.model.check(itemID: "book") }
    await harness.sleep.reads.waitUntilParked()
    #expect(harness.model.playerOpened(itemID: "book"))
    await harness.model.check(itemID: "book")
    #expect(harness.model.lookBackTipGate(for: "book") == .held)

    harness.sleep.reads.release(())
    await foreground.value
    #expect(harness.model.offer == nil)
    #expect(harness.model.lookBackTipGate(for: "book") == .open)
  }

  @Test func aSkippedCheckReadsOnceMoreWhenTheRunningOneFoundNothing() async {
    let harness = Harness()
    await harness.restore(position: Self.endPosition)
    await harness.armWithNight(sleep: [])
    harness.clock.set(Self.closedAt.addingTimeInterval(60 * 60))
    harness.sleep.reads.hold()

    let first = Task { await harness.model.check(itemID: "book") }
    await harness.sleep.reads.waitUntilParked()
    // The Watch's night lands while the morning open is still reading.
    await harness.sleep.set([Self.asleep])
    await harness.model.check(itemID: "book")

    harness.sleep.reads.release(())
    await first.value
    #expect(harness.model.offer != nil)
    #expect(await harness.sleep.windows.count == 2)
  }

  @Test func withNoOverlapAnEmptyCheckReadsOnlyOnce() async {
    let harness = Harness()
    await harness.restore(position: Self.endPosition)
    await harness.armWithNight(sleep: [])
    harness.clock.set(Self.closedAt.addingTimeInterval(60 * 60))

    await harness.model.check(itemID: "book")
    #expect(harness.model.offer == nil)
    #expect(await harness.sleep.windows.count == 1)
  }

  // MARK: - Recent sleep (revision 6)

  @Test func recentSleepIsFoundInTheLastSevenDays() async {
    let harness = Harness()
    let now = Self.t0.addingTimeInterval(2 * 24 * 3_600)
    harness.clock.set(now)
    await harness.sleep.set([Self.asleep])

    #expect(await harness.model.hasRecentSleep())
    let window = await harness.sleep.windows.last
    #expect(window == DateInterval(start: now.addingTimeInterval(-7 * 24 * 3_600), end: now))
  }

  @Test func inBedAloneIsNotRecentSleep() async {
    let harness = Harness()
    harness.clock.set(Self.t0.addingTimeInterval(24 * 3_600))
    await harness.sleep.set([
      SleepInterval(start: Self.onset, end: Self.onset.addingTimeInterval(8 * 3_600), kind: .inBed)
    ])

    #expect(await harness.model.hasRecentSleep() == false)
  }

  @Test func nothingIsReadForRecentSleepWithTheSettingOff() async {
    let harness = Harness(enabled: false)
    await harness.sleep.set([Self.asleep])

    #expect(await harness.model.hasRecentSleep() == false)
    #expect(await harness.sleep.windows.isEmpty)
  }

  // MARK: - Setting

  @Test func turningItOnAsksForHealthAccess() async {
    let harness = Harness(enabled: false)

    await harness.model.setEnabled(true)

    #expect(harness.model.isEnabled)
    #expect(harness.preferences.isEnabled)
    #expect(await harness.sleep.accessRequests == 1)
  }

  @Test func turningItOffClearsTheTraceTheCandidateAndTheOffer() async {
    let harness = Harness()
    await harness.offered()

    await harness.model.setEnabled(false)
    await harness.model.settleRecording()

    #expect(harness.model.offer == nil)
    #expect(harness.preferences.candidate == nil)
    #expect(harness.preferences.isEnabled == false)
    #expect(await harness.store.all().isEmpty)
  }

  // MARK: - Wiring

  @Test func theLoadedBooksProgressEventsReachTheTrace() async {
    let harness = Harness()
    await harness.load(position: 100)
    for second in stride(from: 2, through: 40, by: 2) {
      harness.playback.player.pushProgress(
        PlaybackProgressEvent(
          sequence: 100 + second, itemId: "book", phase: .playing,
          currentTime: 100 + Double(second), listenedDelta: 2))
    }
    await waitUntil { harness.playback.model.currentTime == 140 }
    await harness.model.settleRecording()

    #expect(await harness.store.all().isEmpty == false)
  }

  @Test func theLookBackTipsSleepTimerHookIsUntouched() async {
    let harness = Harness()
    var pauses = 0
    harness.playback.model.onBookSleepTimerPause = { pauses += 1 }
    await harness.load(position: 100)

    harness.playback.player.pushProgress(
      PlaybackProgressEvent(
        sequence: 200, itemId: "book", phase: .paused, currentTime: 100, listenedDelta: 0,
        sleepTimerExpiry: .expired))

    await waitUntil { pauses == 1 }
    #expect(pauses == 1)
  }
}
