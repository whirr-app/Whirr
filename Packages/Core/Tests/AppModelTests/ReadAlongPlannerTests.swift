import AdSkip
import Testing

@testable import AppModel

@Suite struct ReadAlongPlannerTests {
  typealias F = ReadAlongFixtures
  let empty = ReadAlongTimeline()

  func next(
    _ planner: inout ReadAlongPlanner, playhead: Double, rate: Double, timeline: ReadAlongTimeline,
    bookEnd: Double
  ) -> ReadAlongBurst? {
    planner.nextBurst(playhead: playhead, rate: rate, timeline: timeline, bookEnd: bookEnd)
  }

  func miss(_ planner: inout ReadAlongPlanner, _ matched: Bool) -> Bool {
    planner.record(windowMatched: matched)
  }

  @Test(arguments: [(0.5, 60.0), (1.0, 60.0), (2.0, 120.0), (3.0, 180.0)])
  func windowLengthIsAtLeastAMinuteOfWallTime(rate: Double, expected: Double) {
    #expect(ReadAlongPlanner.windowLength(rate: rate) == expected)
  }

  @Test func firstBurstIsOneWindowAtThePlayhead() {
    var planner = ReadAlongPlanner()
    let burst = planner.nextBurst(playhead: 100, rate: 1, timeline: empty, bookEnd: 10_000)
    #expect(burst?.windows == [F.span(100, 160)])
  }

  @Test func laterBurstsAreFiveBackToBackWindows() throws {
    var planner = ReadAlongPlanner()
    _ = planner.nextBurst(playhead: 0, rate: 2, timeline: empty, bookEnd: 10_000)
    let burst = try #require(
      next(&planner, playhead: 0, rate: 2, timeline: empty, bookEnd: 10_000))
    #expect(burst.windows.count == ReadAlongPlanner.burstWindows)
    #expect(burst.windows.first == F.span(0, 120))
    #expect(burst.windows.last == F.span(480, 600))
    #expect(burst.span == F.span(0, 600))
    for (a, b) in zip(burst.windows, burst.windows.dropFirst()) { #expect(a.end == b.start) }
  }

  @Test func halfRateUsesMinuteWindows() throws {
    var planner = ReadAlongPlanner()
    _ = planner.nextBurst(playhead: 0, rate: 0.5, timeline: empty, bookEnd: 10_000)
    let burst = try #require(
      next(&planner, playhead: 0, rate: 0.5, timeline: empty, bookEnd: 10_000))
    #expect(burst.span == F.span(0, 300))
  }

  @Test func restartGoesBackToASingleWindow() throws {
    var planner = ReadAlongPlanner()
    _ = planner.nextBurst(playhead: 0, rate: 1, timeline: empty, bookEnd: 10_000)
    #expect(next(&planner, playhead: 0, rate: 1, timeline: empty, bookEnd: 10_000)?.windows.count == 5)
    planner.restart()
    #expect(next(&planner, playhead: 0, rate: 1, timeline: empty, bookEnd: 10_000)?.windows.count == 1)
  }

  @Test func burstIsClippedAtTheBookEnd() throws {
    var planner = ReadAlongPlanner()
    _ = planner.nextBurst(playhead: 0, rate: 1, timeline: empty, bookEnd: 10_000)
    let burst = try #require(next(&planner, playhead: 0, rate: 1, timeline: empty, bookEnd: 150))
    #expect(burst.windows == [F.span(0, 60), F.span(60, 120), F.span(120, 150)])
  }

  @Test func windowsUnderASecondAreNotPlanned() {
    var planner = ReadAlongPlanner()
    #expect(next(&planner, playhead: 99.5, rate: 1, timeline: empty, bookEnd: 100) == nil)
    #expect(next(&planner, playhead: 100, rate: 1, timeline: empty, bookEnd: 100) == nil)
  }

  @Test func nothingIsPlannedWhileTheLeadIsEnough() {
    var timeline = ReadAlongTimeline()
    timeline.record(window: F.span(0, 360), match: nil)
    var planner = ReadAlongPlanner()
    #expect(next(&planner, playhead: 100, rate: 1, timeline: timeline, bookEnd: 10_000) == nil)
    #expect(next(&planner, playhead: 300, rate: 1, timeline: timeline, bookEnd: 10_000) == nil)
    let refill = planner.nextBurst(playhead: 301, rate: 1, timeline: timeline, bookEnd: 10_000)
    #expect(refill?.span.start == 360)
  }

  @Test func leadScalesWithRate() {
    var timeline = ReadAlongTimeline()
    timeline.record(window: F.span(0, 600), match: nil)
    var planner = ReadAlongPlanner()
    #expect(next(&planner, playhead: 450, rate: 3, timeline: timeline, bookEnd: 10_000) != nil)
    #expect(next(&planner, playhead: 450, rate: 1, timeline: timeline, bookEnd: 10_000) == nil)
  }

  @Test func seekInsideCoverageStartsAtTheCoveredEnd() {
    var timeline = ReadAlongTimeline()
    timeline.record(window: F.span(0, 300), match: nil)
    var planner = ReadAlongPlanner()
    let burst = planner.nextBurst(playhead: 270, rate: 1, timeline: timeline, bookEnd: 10_000)
    #expect(burst?.span.start == 300)
  }

  @Test func seekOutsideCoverageStartsAtThePlayhead() {
    var timeline = ReadAlongTimeline()
    timeline.record(window: F.span(0, 300), match: nil)
    var planner = ReadAlongPlanner()
    let burst = planner.nextBurst(playhead: 5_000, rate: 1, timeline: timeline, bookEnd: 10_000)
    #expect(burst?.span.start == 5_000)
  }

  @Test func delayedWindowRestartsAtThePlayhead() {
    var timeline = ReadAlongTimeline()
    timeline.record(window: F.span(0, 300), match: nil)
    var planner = ReadAlongPlanner()
    let burst = planner.nextBurst(playhead: 320, rate: 1, timeline: timeline, bookEnd: 10_000)
    #expect(burst?.span.start == 320)
  }

  @Test func wordsCutHalfOpen() {
    let words = [0.0, 59.9, 60, 60.1, 120].map { TranscriptWord(text: "w", start: $0, end: $0 + 0.2) }
    let first = ReadAlongBurst.words(words, in: F.span(0, 60))
    let second = ReadAlongBurst.words(words, in: F.span(60, 120))
    #expect(first.map(\.start) == [0, 59.9])
    #expect(second.map(\.start) == [60, 60.1])
  }

  @Test func threeMissesAreLostAndAMatchResets() {
    var planner = ReadAlongPlanner()
    #expect(miss(&planner, false) == false)
    #expect(miss(&planner, false) == false)
    #expect(miss(&planner, true) == false)
    #expect(miss(&planner, false) == false)
    #expect(miss(&planner, false) == false)
    #expect(miss(&planner, false))
  }

  @Test func chapterStartMissThenMatchIsNotLost() {
    var planner = ReadAlongPlanner()
    #expect(miss(&planner, false) == false)
    #expect(miss(&planner, true) == false)
    #expect(miss(&planner, false) == false)
  }

  @Test func restartResetsTheMissCount() {
    var planner = ReadAlongPlanner()
    _ = planner.record(windowMatched: false)
    _ = planner.record(windowMatched: false)
    planner.restart()
    #expect(miss(&planner, false) == false)
  }

}
