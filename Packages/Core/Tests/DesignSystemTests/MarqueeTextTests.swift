import SwiftUI
import Testing

@testable import DesignSystem

@Suite("Marquee text geometry")
struct MarqueeTextTests {

  /// A faded, unellipsized line that stayed centred would hide its start, which is the part that
  /// identifies it. Text that fits must keep the caller's requested alignment.
  @Test
  func overflowingTextStartsAtTheLeadingEdgeAndFittingTextKeepsItsAlignment() {
    #expect(MarqueeTextGeometry.restingAlignment(for: .center, isOverflowing: true) == .leading)
    #expect(MarqueeTextGeometry.restingAlignment(for: .trailing, isOverflowing: true) == .leading)
    #expect(MarqueeTextGeometry.restingAlignment(for: .center, isOverflowing: false) == .center)
    #expect(MarqueeTextGeometry.restingAlignment(for: .leading, isOverflowing: false) == .leading)
  }

  @Test
  func edgeFadeWidthIsZeroWhenTextFitsOrOverflowIsWithinEpsilon() {
    #expect(MarqueeTextGeometry.edgeFadeWidth(overflow: 0, availableWidth: 100) == 0)
    #expect(MarqueeTextGeometry.edgeFadeWidth(overflow: 0.5, availableWidth: 100) == 0)
  }

  @Test
  func edgeFadeWidthIsZeroForNonFiniteOverflow() {
    #expect(MarqueeTextGeometry.edgeFadeWidth(overflow: .nan, availableWidth: 100) == 0)
    #expect(MarqueeTextGeometry.edgeFadeWidth(overflow: .infinity, availableWidth: 100) == 0)
  }

  @Test
  func edgeFadeWidthUsesTheFixedWidthForNormalOverflow() {
    #expect(
      MarqueeTextGeometry.edgeFadeWidth(overflow: 40, availableWidth: 100)
        == MarqueeTextGeometry.defaultEdgeFadeWidth
    )
  }

  @Test
  func edgeFadeWidthIsCappedAtAThirdOfANarrowColumn() {
    #expect(MarqueeTextGeometry.edgeFadeWidth(overflow: 40, availableWidth: 40) == CGFloat(40) / 3)
  }

  @Test
  func isOverflowingDetectsRealOverflow() {
    #expect(
      MarqueeTextGeometry.isOverflowing(
        contentWidth: 140, availableWidth: 100, isAccessibilitySize: false
      )
    )
  }

  @Test
  func isOverflowingIsFalseWithinRoundingEpsilon() {
    #expect(
      MarqueeTextGeometry.isOverflowing(
        contentWidth: 100.5, availableWidth: 100, isAccessibilitySize: false
      ) == false
    )
  }

  @Test
  func isOverflowingIsFalseAtAccessibilitySizes() {
    #expect(
      MarqueeTextGeometry.isOverflowing(
        contentWidth: 140, availableWidth: 100, isAccessibilitySize: true
      ) == false
    )
  }

  @Test
  func isOverflowingIsFalseForUnresolvedWidths() {
    let unresolvedWidths: [CGFloat] = [0, -1, .infinity, .nan]

    for width in unresolvedWidths {
      #expect(
        MarqueeTextGeometry.isOverflowing(
          contentWidth: 140, availableWidth: width, isAccessibilitySize: false
        ) == false
      )
      #expect(
        MarqueeTextGeometry.isOverflowing(
          contentWidth: width, availableWidth: 100, isAccessibilitySize: false
        ) == false
      )
    }
  }

  /// Visual fading is independent of Reduce Motion: motion policy affects the keyframe pass, not
  /// whether a resting overflowing line should be softened at its trailing edge.
  @Test
  func isOverflowingRemainsTrueUnderTheReduceMotionContract() {
    #expect(
      MarqueeTextGeometry.isOverflowing(
        contentWidth: 140, availableWidth: 100, isAccessibilitySize: false
      )
    )
  }

  @Test
  func suspendedMarqueeStaysAtRestEvenWhenTextOverflows() {
    #expect(
      MarqueeTextGeometry.shouldScroll(
        contentWidth: 240, availableWidth: 100, reduceMotion: false, isSuspended: true) == false)
    #expect(
      MarqueeTextGeometry.shouldScroll(
        contentWidth: 240, availableWidth: 100, reduceMotion: false, isSuspended: false))
  }

  @Test
  func accessibilitySizeDoesNotScrollEvenWhenTextOverflows() {
    #expect(
      MarqueeTextGeometry.shouldScroll(
        contentWidth: 240,
        availableWidth: 100,
        reduceMotion: false,
        isAccessibilitySize: true
      ) == false
    )
  }

  @Test
  func accessibilitySizeResolvesToTwoLinesAndStandardSizeRemainsSingleLine() {
    #expect(MarqueeTextGeometry.resolvedLineLimit(isAccessibilitySize: true) == 2)
    #expect(MarqueeTextGeometry.resolvedLineLimit(isAccessibilitySize: false) == 1)
  }

  @Test
  func doesNotScrollWhenTextFitsAvailableWidth() {
    #expect(
      MarqueeTextGeometry.shouldScroll(
        contentWidth: 100, availableWidth: 100, reduceMotion: false
      ) == false
    )
  }

  @Test
  func doesNotScrollWhenOverflowIsWithinRoundingEpsilon() {
    #expect(
      MarqueeTextGeometry.shouldScroll(
        contentWidth: 100.25, availableWidth: 100, reduceMotion: false
      ) == false
    )
  }

  @Test
  func scrollsWhenTextExceedsAvailableWidth() {
    #expect(
      MarqueeTextGeometry.shouldScroll(
        contentWidth: 140, availableWidth: 100, reduceMotion: false
      )
    )
  }

  @Test
  func doesNotScrollUnderReduceMotion() {
    #expect(
      MarqueeTextGeometry.shouldScroll(
        contentWidth: 140, availableWidth: 100, reduceMotion: true
      ) == false
    )
  }

  @Test
  func doesNotScrollWhenAvailableWidthIsUnresolved() {
    let unresolvedWidths: [CGFloat] = [0, -1, .infinity, .nan]

    for availableWidth in unresolvedWidths {
      #expect(
        MarqueeTextGeometry.shouldScroll(
          contentWidth: 140, availableWidth: availableWidth, reduceMotion: false
        ) == false
      )
    }
  }

  /// The line travels until the copy that follows it sits exactly where the line began, so the
  /// restart at the start is invisible.
  @Test
  func loopDistanceIsTheTitlePlusTheGapBeforeItsCopy() {
    #expect(
      MarqueeTextGeometry.loopDistance(contentWidth: 140, availableWidth: 100)
        == 140 + MarqueeTextGeometry.loopGap
    )
  }

  @Test
  func loopDistanceIsZeroWhenTextFitsOrOverflowIsWithinEpsilon() {
    #expect(MarqueeTextGeometry.loopDistance(contentWidth: 90, availableWidth: 100) == 0)
    #expect(MarqueeTextGeometry.loopDistance(contentWidth: 100.5, availableWidth: 100) == 0)
  }

  @Test(arguments: [CGFloat.zero, -1, .nan, .infinity])
  func loopDistanceIsZeroForUnresolvedWidths(width: CGFloat) {
    #expect(MarqueeTextGeometry.loopDistance(contentWidth: 140, availableWidth: width) == 0)
    #expect(MarqueeTextGeometry.loopDistance(contentWidth: width, availableWidth: 100) == 0)
  }

  @Test
  func travelDurationScalesWithDistance() {
    let shorter = MarqueeTextGeometry.travelDuration(distance: 60, pointsPerSecond: 30)
    let longer = MarqueeTextGeometry.travelDuration(distance: 120, pointsPerSecond: 30)

    #expect(shorter == 2)
    #expect(longer == shorter * 2)
  }

  @Test
  func travelDurationHasAFloorForShortOverflows() {
    #expect(
      MarqueeTextGeometry.travelDuration(distance: 3, pointsPerSecond: 30)
        == MarqueeTextGeometry.minimumTravelSeconds
    )
  }

  /// Measured from screen recordings of the system Music mini player: a 325pt loop took 9.25s and
  /// a 239pt loop 6.78s, the same average pace for both.
  @Test(arguments: [(CGFloat(325), 9.25), (CGFloat(239), 6.78)])
  func defaultPaceMatchesTheSystemPlayer(distance: CGFloat, measuredSeconds: Double) {
    let duration = MarqueeTextGeometry.travelDuration(
      distance: distance, pointsPerSecond: MarqueeTextGeometry.defaultPointsPerSecond)

    #expect(abs(duration - measuredSeconds) < 0.1)
  }

  /// Progress of the system player's line at each tenth of a pass, averaged over three recorded
  /// passes of two titles. The line sets off at speed and spends most of the pass slowing down.
  @Test(arguments: [
    (0.1, 0.126), (0.2, 0.267), (0.3, 0.415), (0.4, 0.555), (0.5, 0.685),
    (0.6, 0.794), (0.7, 0.882), (0.8, 0.944), (0.9, 0.983),
  ])
  func travelCurveFollowsTheMeasuredSystemPass(time: Double, measuredProgress: Double) {
    #expect(abs(MarqueeTextGeometry.travelCurve.value(at: time) - measuredProgress) < 0.015)
  }

  @Test
  func travelCurveSetsOffWithoutEasingInAndComesToRest() {
    #expect(MarqueeTextGeometry.travelCurve.velocity(at: 0) >= 1)
    #expect(MarqueeTextGeometry.travelCurve.velocity(at: 1) < 0.01)
  }

  @Test
  func edgeFadesFollowThePassPhase() {
    let expectedWidth = MarqueeTextGeometry.defaultEdgeFadeWidth

    #expect(
      MarqueeTextGeometry.edgeFades(phase: .atStart, distance: 40, availableWidth: 100)
        == (leading: 0, trailing: expectedWidth)
    )
    #expect(
      MarqueeTextGeometry.edgeFades(phase: .travelling, distance: 40, availableWidth: 100)
        == (leading: expectedWidth, trailing: expectedWidth)
    )
  }
}
