import Foundation
import Persistence
import Testing

@testable import AppModel

@Suite struct SleptThroughWindowTests {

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

  /// The window the offer model would build: resolved with sleep from `onset` minutes on, the
  /// book where the trace left it unless `currentPosition` says otherwise.
  private static func window(
    _ samples: [ListeningTraceSample], onset: Double, currentPosition: Double? = nil
  ) throws -> SleptThroughWindow {
    let stretch = try #require(SleepRewindResolver.lastStretch(of: samples))
    let target = try #require(
      SleepRewindResolver.resolve(
        samples: samples,
        intervals: [SleepInterval(start: at(onset), end: at(onset + 300), kind: .asleep)],
        currentPosition: currentPosition ?? samples.last?.position ?? 0))
    return try #require(SleptThroughWindow(target: target, stretch: stretch))
  }

  private static func close(_ date: Date?, _ expected: Date) -> Bool {
    guard let date else { return false }
    return abs(date.timeIntervalSince(expected)) < 0.001
  }

  // MARK: - Extent

  @Test func theWindowIsSevenMinutesBeforeTheOnsetAndThreeAfter() throws {
    let window = try Self.window(Self.run(1, from: 0, to: 60, position: 1_000), onset: 30)

    #expect(window.itemID == "book-1")
    #expect(window.onset == Self.at(30))
    #expect(window.onsetPosition == 2_800)
    #expect(window.landing == 2_680)
    #expect(window.end == 2_980)
    #expect(window.reach == 600)
  }

  @Test func theEndIsCappedAtTheStretchsEnd() throws {
    // The trace ends at book second 4,600.
    let window = try Self.window(Self.run(1, from: 0, to: 60, position: 1_000), onset: 58.5)

    #expect(window.onsetPosition == 4_510)
    #expect(window.end == 4_600)
    #expect(window.reach == 4_600 - 4_090)
    #expect(window.laterLimit == 4_600)
  }

  @Test func aStretchEndingBeforeTheOnsetStillCoversTheLanding() throws {
    // Asleep at 25 minutes; at 30 a seek back to before the onset, then a minute more.
    var samples = Self.run(1, from: 0, to: 30, position: 1_000, closing: .break)
    samples += Self.run(2, from: 30, to: 31, position: 2_390)
    let window = try Self.window(samples, onset: 25, currentPosition: 2_510)

    #expect(window.onsetPosition == 2_500)
    #expect(window.end == 2_450)
    #expect(window.end < window.onsetPosition)
    #expect(window.landing == 2_380)
    #expect(window.end - window.reach < window.landing)
  }

  @Test func theStartIsClampedAtTheBooksStart() throws {
    let window = try Self.window(Self.run(1, from: 0, to: 60, position: 0), onset: 5)

    #expect(window.onsetPosition == 300)
    #expect(window.end == 480)
    #expect(window.reach == 480)
  }

  @Test func theReachTakesInALandingFurtherBackThanSevenMinutes() throws {
    let samples = Self.run(1, from: 0, to: 60, position: 1_000)
    let stretch = try #require(SleepRewindResolver.lastStretch(of: samples))
    // As at a fast rate: the landing two minutes of clock before the onset is 500 book s back.
    let target = SleepRewindTarget(
      itemID: "book-1", onset: Self.at(30), onsetPosition: 2_800, position: 2_300,
      skippedBack: 2_300)
    let window = try #require(SleptThroughWindow(target: target, stretch: stretch))

    #expect(window.end - window.reach == 2_300)
  }

  @Test func showLaterIsLimitedToThirtyMinutesPastTheEnd() throws {
    // The trace runs to book second 6,400; the window ends at 1,780.
    let window = try Self.window(Self.run(1, from: 0, to: 90, position: 1_000), onset: 10)

    #expect(window.end == 1_780)
    #expect(window.laterLimit == 1_780 + LookBackPlan.maximumReach)
  }

  // MARK: - Clock time

  @Test func clockTimeInTheOnsetRun() throws {
    let window = try Self.window(Self.run(1, from: 0, to: 60, position: 1_000), onset: 30)

    #expect(Self.close(window.clockTime(at: 2_800), Self.at(30)))
    #expect(Self.close(window.clockTime(at: 2_410), Self.at(23.5)))
  }

  @Test func clockTimeAcrossAForwardBreak() throws {
    // Asleep at 10 in the first run; at 20 a skip forward.
    var samples = Self.run(1, from: 0, to: 20, position: 1_000, closing: .break)
    samples += Self.run(2, from: 20, to: 60, position: 5_000)
    let window = try Self.window(samples, onset: 10)

    #expect(Self.close(window.clockTime(at: 5_600), Self.at(30)))
  }

  @Test func clockTimeBeforeTheOnsetRun() throws {
    // Asleep at 30 in the second run; the first run's text is earlier.
    var samples = Self.run(1, from: 0, to: 20, position: 1_000, closing: .break)
    samples += Self.run(2, from: 20, to: 60, position: 5_000)
    let window = try Self.window(samples, onset: 30)

    #expect(Self.close(window.clockTime(at: 1_600), Self.at(10)))
  }

  @Test func clockTimeAfterABackwardSeekPicksTheRunAfterTheOnset() throws {
    // Book seconds 1,500–2,200 play twice: before the onset run and after a seek back from it.
    var samples = Self.run(1, from: 0, to: 20, position: 1_000, closing: .break)
    samples += Self.run(2, from: 20, to: 40, position: 5_000, closing: .break)
    samples += Self.run(3, from: 40, to: 60, position: 1_500)
    let stretch = try #require(SleepRewindResolver.lastStretch(of: samples))
    let target = SleepRewindTarget(
      itemID: "book-1", onset: Self.at(30), onsetPosition: 5_600, position: 5_480,
      skippedBack: 0)
    let window = try #require(SleptThroughWindow(target: target, stretch: stretch))

    #expect(Self.close(window.clockTime(at: 1_600), Self.at(40 + 100.0 / 60)))
  }

  @Test func clockTimeOutsideTheTraceIsNil() throws {
    let window = try Self.window(Self.run(1, from: 0, to: 60, position: 1_000), onset: 30)

    #expect(window.clockTime(at: 999) == nil)
    #expect(window.clockTime(at: 4_601) == nil)
  }

  @Test func clockTimeAcrossADaylightSavingChangeIsAbsolute() throws {
    // 2026-03-29 00:30 UTC: the UK clocks go forward at 01:00 UTC that night.
    let start = Date(timeIntervalSince1970: 1_774_744_200)
    let samples = (0...480).map { step in
      ListeningTraceSample(
        itemID: "book-1", recordedAt: start.addingTimeInterval(Double(step) * 15),
        position: Double(step) * 15, runId: 1, closing: step == 480 ? .stop : nil)
    }
    let onset = start.addingTimeInterval(60 * 60)
    let stretch = try #require(SleepRewindResolver.lastStretch(of: samples))
    let target = try #require(
      SleepRewindResolver.resolve(
        samples: samples,
        intervals: [SleepInterval(start: onset, end: onset.addingTimeInterval(3_600), kind: .asleep)],
        currentPosition: 7_200))
    let window = try #require(SleptThroughWindow(target: target, stretch: stretch))

    #expect(Self.close(window.clockTime(at: 3_900), start.addingTimeInterval(3_900)))
  }
}
