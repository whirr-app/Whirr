import Testing

@testable import AppModel

@Suite struct ReadAlongTimelineTests {
  typealias F = ReadAlongFixtures

  @Test func wordIsTheLastAnchorAtOrBefore() {
    var timeline = ReadAlongTimeline()
    timeline.record(window: F.span(0, 60), match: F.steady(from: 100, at: 1, count: 20))
    #expect(timeline.word(at: 1) == 100)
    #expect(timeline.word(at: 5.5) == 104)
    #expect(timeline.word(at: 0.5) == nil)
  }

  @Test func uncoveredTimeHasNoWord() {
    var timeline = ReadAlongTimeline()
    timeline.record(window: F.span(0, 60), match: F.steady(from: 0, at: 1, count: 50))
    #expect(timeline.word(at: 70) == nil)
    #expect(timeline.coveredThrough(from: 70) == nil)
  }

  @Test func staleAnchorSaysNothing() {
    var timeline = ReadAlongTimeline()
    timeline.record(window: F.span(0, 60), match: F.steady(from: 0, at: 1, count: 5))
    #expect(timeline.word(at: 5) == 4)
    #expect(timeline.word(at: 5 + ReadAlongTimeline.anchorMaxAge) == 4)
    #expect(timeline.word(at: 5 + ReadAlongTimeline.anchorMaxAge + 0.1) == nil)
  }

  @Test func gapIsCoveredButHasNoWord() {
    var timeline = ReadAlongTimeline()
    timeline.record(window: F.span(0, 60), match: F.steady(from: 0, at: 1, count: 58))
    timeline.record(window: F.span(60, 120), match: nil)
    timeline.record(window: F.span(120, 180), match: F.steady(from: 400, at: 121, count: 50))
    #expect(timeline.word(at: 90) == nil)
    #expect(timeline.word(at: 59) == 57)
    #expect(timeline.word(at: 121) == 400)
    #expect(timeline.coveredThrough(from: 10) == 180)
  }

  @Test func coverageStopsAtAnUnrecordedHole() {
    var timeline = ReadAlongTimeline()
    timeline.record(window: F.span(0, 60), match: nil)
    timeline.record(window: F.span(60, 120), match: nil)
    timeline.record(window: F.span(180, 240), match: nil)
    #expect(timeline.coveredThrough(from: 30) == 120)
    #expect(timeline.coveredThrough(from: 119.9) == 120)
    #expect(timeline.coveredThrough(from: 120) == nil)
    #expect(timeline.coveredThrough(from: 200) == 240)
  }

  @Test func backwardsAnchorsAreDropped() {
    var timeline = ReadAlongTimeline()
    let match = F.match([(100, 1), (101, 2), (50, 3), (102, 4), (99, 5), (103, 6)])
    timeline.record(window: F.span(0, 60), match: match)
    #expect(timeline.word(at: 3) == 101)
    #expect(timeline.word(at: 5) == 102)
    #expect(timeline.word(at: 6) == 103)
  }

  @Test func onlyExactPairsInsideTheSpanAnchor() {
    var timeline = ReadAlongTimeline()
    let match = BookTextMatch(
      landing: 12, first: 10, confidence: 1,
      pairs: [
        .init(bookWord: 10, start: 5, isExact: false), .init(bookWord: 11, start: 8, isExact: true),
        .init(bookWord: 12, start: 65, isExact: true),
      ])
    timeline.record(window: F.span(0, 60), match: match)
    #expect(timeline.word(at: 6) == nil)
    #expect(timeline.word(at: 9) == 11)
    #expect(timeline.word(at: 28) == 11)
  }

  @Test func overlappingRecordReplacesTheEarlierSpan() {
    var timeline = ReadAlongTimeline()
    timeline.record(window: F.span(0, 60), match: F.steady(from: 0, at: 1, count: 58))
    timeline.record(window: F.span(30, 90), match: F.steady(from: 1_000, at: 31, count: 50))
    #expect(timeline.word(at: 29) == 28)
    #expect(timeline.word(at: 40) == 1_009)
    #expect(timeline.coveredThrough(from: 0) == 90)
  }

  @Test func reRecordingTheSameSpanKeepsOneCopy() {
    var timeline = ReadAlongTimeline()
    timeline.record(window: F.span(0, 60), match: F.steady(from: 0, at: 1, count: 20))
    timeline.record(window: F.span(0, 60), match: nil)
    #expect(timeline.word(at: 10) == nil)
    timeline.record(window: F.span(0, 60), match: F.steady(from: 500, at: 1, count: 20))
    #expect(timeline.word(at: 10) == 509)
    #expect(timeline.coveredThrough(from: 0) == 60)
  }

  @Test func predictionExtrapolatesAtTheMeasuredRate() {
    var timeline = ReadAlongTimeline()
    #expect(timeline.predictedWord(at: 5) == nil)
    timeline.record(window: F.span(0, 60), match: F.steady(from: 100, at: 10, count: 20))
    #expect(timeline.predictedWord(at: 9) == nil)
    #expect(timeline.predictedWord(at: 40) == 100 + 19 + Int(11 * 1.0))
  }

  @Test func predictionFallsBackToTheDefaultRate() {
    var timeline = ReadAlongTimeline()
    timeline.record(window: F.span(0, 60), match: F.match([(100, 10), (101, 11)]))
    #expect(timeline.predictedWord(at: 21) == 101 + Int(10 * 2.7))
  }
}
