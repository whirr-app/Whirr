import Foundation
import Persistence
import Testing

@testable import AppModel

@Suite struct SleepRewindResolverTests {

  /// 23:00 UTC.
  private static let t0 = Date(timeIntervalSince1970: 1_800_010_800)

  private static func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }

  /// One run at 1×, sampled every 15 s from `from` to `to` minutes, starting at `position`.
  private static func run(
    _ runId: Int64, from: Double, to: Double, position: Double,
    closing: ListeningTraceClosing? = .stop
  ) -> [ListeningTraceSample] {
    let count = Int(((to - from) * 4).rounded())
    return (0...count).map { step in
      let minutes = from + Double(step) / 4
      return ListeningTraceSample(
        itemID: "book-1", recordedAt: at(minutes), position: position + (minutes - from) * 60,
        runId: runId, closing: step == count ? closing : nil)
    }
  }

  private static func asleep(_ from: Double, _ to: Double) -> SleepInterval {
    SleepInterval(start: at(from), end: at(to), kind: .asleep)
  }

  /// Book seconds at the end of a run from minute 0 to 60 starting at 1,000.
  private static let endPosition: Double = 1_000 + 3_600

  @Test func onsetInsideARunGivesTheInterpolatedTargetTwoMinutesEarlier() throws {
    let samples = Self.run(1, from: 0, to: 60, position: 1_000)
    let target = try #require(
      SleepRewindResolver.resolve(
        samples: samples, intervals: [Self.asleep(30.1, 300)], currentPosition: Self.endPosition))

    #expect(target.onset == Self.at(30.1))
    #expect(abs(target.position - (1_000 + 28.1 * 60)) < 0.001)
    #expect(abs(target.skippedBack - (Self.endPosition - target.position)) < 0.001)
    #expect(target.itemID == "book-1")
  }

  @Test func onsetAcrossABreakStillResolvesInTheLaterRun() throws {
    var samples = Self.run(1, from: 0, to: 20, position: 1_000, closing: .break)
    // A seek back 5 minutes, then playback carries on to minute 60.
    samples += Self.run(2, from: 20, to: 60, position: 1_000 + 15 * 60)
    let current = 1_000 + 15 * 60 + 40 * 60.0
    let target = try #require(
      SleepRewindResolver.resolve(
        samples: samples, intervals: [Self.asleep(40, 300)], currentPosition: current))

    #expect(abs(target.position - (1_000 + 15 * 60 + 18 * 60)) < 0.001)
  }

  @Test func theTargetClampsToTheStartOfTheRunHoldingOnset() throws {
    var samples = Self.run(1, from: 0, to: 20, position: 1_000, closing: .break)
    samples += Self.run(2, from: 20, to: 60, position: 9_000)
    let target = try #require(
      SleepRewindResolver.resolve(
        samples: samples, intervals: [Self.asleep(21, 300)], currentPosition: 9_000 + 2_400))

    #expect(target.position == 9_000)
  }

  @Test func theOnsetPositionIsTheBookPositionPlayingAtTheOnset() throws {
    let samples = Self.run(1, from: 0, to: 60, position: 1_000)
    let target = try #require(
      SleepRewindResolver.resolve(
        samples: samples, intervals: [Self.asleep(30.1, 300)], currentPosition: Self.endPosition))

    #expect(abs(target.onsetPosition - (1_000 + 30.1 * 60)) < 0.001)
  }

  @Test func theOnsetPositionIsNotClampedWithTheTarget() throws {
    var samples = Self.run(1, from: 0, to: 20, position: 1_000, closing: .break)
    samples += Self.run(2, from: 20, to: 60, position: 9_000)
    let target = try #require(
      SleepRewindResolver.resolve(
        samples: samples, intervals: [Self.asleep(21, 300)], currentPosition: 9_000 + 2_400))

    #expect(target.position == 9_000)
    #expect(abs(target.onsetPosition - 9_060) < 0.001)
  }

  @Test func anOnsetInAGapBetweenRunsTakesTheEarlierRunsLastPosition() throws {
    // A break, then nothing recorded for five minutes before the next run.
    var samples = Self.run(1, from: 0, to: 20, position: 1_000, closing: .break)
    samples += Self.run(2, from: 25, to: 60, position: 3_000)
    let target = try #require(
      SleepRewindResolver.resolve(
        samples: samples, intervals: [Self.asleep(22, 300)], currentPosition: 3_000 + 2_100))

    #expect(target.onsetPosition == 1_000 + 1_200)
    #expect(target.position == 1_000 + 1_200)
  }

  @Test func aBriefDipBeforeSustainedSleepIsIgnored() throws {
    let samples = Self.run(1, from: 0, to: 60, position: 1_000)
    let intervals = [
      Self.asleep(10, 13),
      SleepInterval(start: Self.at(13), end: Self.at(25), kind: .awake),
      Self.asleep(25, 300),
    ]
    let target = try #require(
      SleepRewindResolver.resolve(
        samples: samples, intervals: intervals, currentPosition: Self.endPosition))

    #expect(target.onset == Self.at(25))
  }

  @Test func sustainedSleepMadeOfSeveralStagesCounts() throws {
    let samples = Self.run(1, from: 0, to: 60, position: 1_000)
    let intervals = [Self.asleep(30, 34), Self.asleep(34, 37), Self.asleep(37, 45)]
    let target = SleepRewindResolver.resolve(
      samples: samples, intervals: intervals, currentPosition: Self.endPosition)

    #expect(target?.onset == Self.at(30))
  }

  @Test func inBedAloneGivesNothing() {
    let samples = Self.run(1, from: 0, to: 60, position: 1_000)
    let intervals = [SleepInterval(start: Self.at(10), end: Self.at(300), kind: .inBed)]

    #expect(
      SleepRewindResolver.resolve(
        samples: samples, intervals: intervals, currentPosition: Self.endPosition) == nil)
  }

  @Test func onsetAfterTheLastSampleGivesNothing() {
    let samples = Self.run(1, from: 0, to: 60, position: 1_000)

    #expect(
      SleepRewindResolver.resolve(
        samples: samples, intervals: [Self.asleep(61, 300)], currentPosition: Self.endPosition)
        == nil)
  }

  @Test func anUnclosedRunEndsAtItsLastSample() throws {
    let samples = Self.run(1, from: 0, to: 60, position: 1_000, closing: nil)

    #expect(
      SleepRewindResolver.resolve(
        samples: samples, intervals: [Self.asleep(70, 300)], currentPosition: Self.endPosition)
        == nil)
    #expect(
      SleepRewindResolver.resolve(
        samples: samples, intervals: [Self.asleep(50, 300)], currentPosition: Self.endPosition)
        != nil)
  }

  @Test func onsetInAGapAfterAStopGivesNothing() {
    var samples = Self.run(1, from: 0, to: 20, position: 1_000)
    samples += Self.run(2, from: 40, to: 60, position: 1_000 + 20 * 60)

    #expect(
      SleepRewindResolver.resolve(
        samples: samples, intervals: [Self.asleep(30, 300)],
        currentPosition: 1_000 + 40 * 60) == nil)
  }

  @Test func onsetDuringAnEarlierStoppedStretchIsNotOffered() {
    // Asleep in the first stretch, which then stopped; they woke and listened again.
    var samples = Self.run(1, from: 0, to: 20, position: 1_000)
    samples += Self.run(2, from: 40, to: 60, position: 1_000 + 20 * 60)
    let intervals = [Self.asleep(10, 38)]

    #expect(
      SleepRewindResolver.resolve(
        samples: samples, intervals: intervals, currentPosition: 1_000 + 40 * 60) == nil)
  }

  @Test func aBookThatMovedSinceGivesNothing() {
    let samples = Self.run(1, from: 0, to: 60, position: 1_000)

    #expect(
      SleepRewindResolver.resolve(
        samples: samples, intervals: [Self.asleep(30, 300)],
        currentPosition: Self.endPosition + 61) == nil)
    #expect(
      SleepRewindResolver.resolve(
        samples: samples, intervals: [Self.asleep(30, 300)],
        currentPosition: Self.endPosition + 59) != nil)
  }

  @Test func aMorningResumeStandsInForTheMovedSinceGuardAndTheSkipIsLive() throws {
    let samples = Self.run(1, from: 0, to: 60, position: 1_000)
    let live = Self.endPosition + 300

    let target = try #require(
      SleepRewindResolver.resolve(
        samples: samples, intervals: [Self.asleep(30, 300)], currentPosition: live,
        resumedFrom: Self.endPosition))
    #expect(target.position == 1_000 + 28 * 60)
    #expect(target.skippedBack == live - target.position)

    #expect(
      SleepRewindResolver.resolve(
        samples: samples, intervals: [Self.asleep(30, 300)], currentPosition: live,
        resumedFrom: Self.endPosition - 900) == nil)
  }

  @Test func underTwoMinutesBackGivesNothing() {
    let samples = Self.run(1, from: 0, to: 60, position: 1_000)

    // Onset at 59 → target at 57, three minutes back: offered.
    #expect(
      SleepRewindResolver.resolve(
        samples: samples, intervals: [Self.asleep(59, 300)], currentPosition: Self.endPosition)
        != nil)
    // Onset at 59.9 with a 1-minute lead → target at 58.9, 66 s back: not offered.
    #expect(
      SleepRewindResolver.resolve(
        samples: samples, intervals: [Self.asleep(59.9, 300)], currentPosition: Self.endPosition,
        lead: 60) == nil)
  }

  @Test func anEmptyTraceGivesNothing() {
    #expect(
      SleepRewindResolver.resolve(
        samples: [], intervals: [Self.asleep(0, 300)], currentPosition: 0) == nil)
  }

  @Test func crossingMidnightAndADaylightSavingChangeUsesAbsoluteTime() throws {
    // 2026-03-29 00:30 UTC: the UK clocks go forward at 01:00 UTC that night.
    let start = Date(timeIntervalSince1970: 1_774_744_200)
    let samples = (0...480).map { step in
      ListeningTraceSample(
        itemID: "book-1", recordedAt: start.addingTimeInterval(Double(step) * 15),
        position: Double(step) * 15, runId: 1, closing: step == 480 ? .stop : nil)
    }
    let onset = start.addingTimeInterval(60 * 60)
    let target = try #require(
      SleepRewindResolver.resolve(
        samples: samples,
        intervals: [SleepInterval(start: onset, end: onset.addingTimeInterval(3_600), kind: .asleep)],
        currentPosition: 7_200))

    #expect(target.position == 58 * 60)
  }
}
