import Foundation
import Testing

@testable import DesignSystem

/// The marquee's loop is handed to Core Animation as keyframes so it keeps moving while the main
/// thread is busy. These pin what a viewer sees at each moment of the loop, sampled the way the
/// render server plays it.
@Suite("Marquee loop timeline")
struct MarqueeLoopTimelineTests {
  private let distance: CGFloat = 60
  private let pointsPerSecond: CGFloat = 30
  private var dwell: Double { MarqueeTextGeometry.dwellSeconds }
  private var travel: Double {
    MarqueeTextGeometry.travelDuration(distance: distance, pointsPerSecond: pointsPerSecond)
  }
  private var beat: Double { MarqueeLoopTimeline.edgeFadeBeat }

  private func timeline() throws -> MarqueeLoopTimeline {
    try #require(
      MarqueeTextGeometry.loopTimeline(distance: distance, pointsPerSecond: pointsPerSecond))
  }

  @Test
  func oneCycleCoversTheDwellAndOneTravel() throws {
    #expect(try timeline().cycleDuration == dwell + travel)
  }

  @Test
  func theLineRestsAtTheStartWithItsPrefixClearForTheWholeFirstDwell() throws {
    let timeline = try timeline()

    for elapsed in stride(from: 0, to: dwell, by: 0.2) {
      #expect(timeline.offset(atElapsed: elapsed) == 0)
      #expect(timeline.leadingEdgeCover(atElapsed: elapsed) == 1)
    }
  }

  @Test
  func aPassFollowsTheMeasuredCurveLeftByTheLoopDistance() throws {
    let timeline = try timeline()

    for progress in [0.1, 0.5, 0.9] {
      let expected = -Double(distance) * MarqueeTextGeometry.travelCurve.value(at: progress)
      let offset = timeline.offset(atElapsed: dwell + travel * progress)
      #expect(abs(offset - expected) < 0.001)
    }
    #expect(abs(timeline.offset(atElapsed: dwell + travel - 0.0001) + Double(distance)) < 0.01)
  }

  @Test
  func theLineNeverTravelsBackTowardTheTrailingEdge() throws {
    let timeline = try timeline()
    var previous = timeline.offset(atElapsed: dwell)

    for elapsed in stride(from: dwell, to: dwell + travel, by: 0.05) {
      let offset = timeline.offset(atElapsed: elapsed)
      #expect(offset <= previous)
      previous = offset
    }
  }

  /// The copy that followed the line round sits where the line began, so the jump back is unseen.
  @Test
  func theNextCycleStartsBackAtRestAndDwellsAgain() throws {
    let timeline = try timeline()
    let cycle = timeline.cycleDuration

    for elapsed in stride(from: cycle, to: cycle + dwell, by: 0.2) {
      #expect(timeline.offset(atElapsed: elapsed) == 0)
    }
    #expect(
      abs(
        timeline.offset(atElapsed: cycle + dwell + travel * 0.5)
          - timeline.offset(atElapsed: dwell + travel * 0.5)) < 0.001)
  }

  @Test
  func theLeadingFadeComesInOverABeatAsThePassSetsOff() throws {
    let timeline = try timeline()

    #expect(timeline.leadingEdgeCover(atElapsed: dwell) == 1)
    let midBeat = timeline.leadingEdgeCover(atElapsed: dwell + beat / 2)
    #expect(midBeat > 0 && midBeat < 1)
    #expect(timeline.leadingEdgeCover(atElapsed: dwell + beat) == 0)
  }

  @Test(arguments: [60.0, 320.0, 900.0])
  func leadingFadeClearsInTheGapBeforeThePrefixReturns(distance: CGFloat) throws {
    let timeline = try #require(
      MarqueeTextGeometry.loopTimeline(distance: distance, pointsPerSecond: pointsPerSecond))
    let cycle = timeline.cycleDuration

    for elapsed in stride(from: dwell + beat, to: cycle, by: 1.0 / 60) {
      let remaining = Double(distance) + timeline.offset(atElapsed: elapsed)
      let cover = timeline.leadingEdgeCover(atElapsed: elapsed)
      if remaining > MarqueeTextGeometry.loopGap {
        #expect(cover == 0)
      } else if remaining < MarqueeTextGeometry.defaultEdgeFadeWidth {
        #expect(cover == 1)
      }
    }
    #expect(timeline.leadingEdgeCover(atElapsed: cycle) == 1)
    #expect(timeline.leadingEdgeCover(atElapsed: cycle + dwell - 0.01) == 1)
  }

  @Test
  func keyframesAreWellFormedForCoreAnimation() throws {
    let timeline = try timeline()

    for track in [timeline.offset, timeline.leadingEdgeCover] {
      #expect(track.keyTimes.first == 0)
      #expect(track.keyTimes.last == 1)
      #expect(zip(track.keyTimes, track.keyTimes.dropFirst()).allSatisfy { $0 <= $1 })
      #expect(track.values.count == track.keyTimes.count)
      #expect(track.segments.count == track.keyTimes.count - 1)
    }
  }

  @Test(arguments: [CGFloat.zero, -10, .nan, .infinity, -.infinity])
  func nothingToTravelHasNoLoop(distance: CGFloat) {
    #expect(MarqueeTextGeometry.loopTimeline(distance: distance, pointsPerSecond: 30) == nil)
  }
}
