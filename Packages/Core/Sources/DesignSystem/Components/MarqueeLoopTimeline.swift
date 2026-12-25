import SwiftUI

/// One property's keyframes across a marquee cycle, in the shape Core Animation plays them: key
/// times as fractions of the cycle, a value at each, and the curve of each segment between them.
public struct MarqueeKeyframeTrack: Sendable, Equatable {
  public enum Segment: Sendable, Equatable {
    /// Constant pace; a hold when both ends share a value.
    case linear
    /// `MarqueeTextGeometry.travelCurve`.
    case travel
    /// The ease-in-out of the edge-fade beat.
    case fade
  }

  public let keyTimes: [Double]
  public let values: [Double]
  public let segments: [Segment]

  /// The value at `fraction` of the cycle, interpolated the way the render server does.
  func value(atFraction fraction: Double) -> Double {
    guard
      let index = keyTimes.indices.dropLast().last(where: { keyTimes[$0] <= fraction })
    else {
      return values.first ?? 0
    }
    let start = keyTimes[index]
    let end = keyTimes[index + 1]
    let progress = end > start ? min(max((fraction - start) / (end - start), 0), 1) : 1
    let eased: Double
    switch segments[index] {
    case .linear: eased = progress
    case .travel: eased = MarqueeTextGeometry.travelCurve.value(at: progress)
    case .fade: eased = UnitCurve.easeInOut.value(at: progress)
    }
    return values[index] + (values[index + 1] - values[index]) * eased
  }
}

/// The marquee's repeating cycle as Core Animation keyframes, so the render server plays it and a
/// busy main thread (a tab switch building its screen) cannot stall it.
///
/// The line dwells, then travels left until the following copy sits exactly where it began.
/// The leading fade clears while the gap between copies crosses it, before the cycle repeats.
public struct MarqueeLoopTimeline: Sendable, Equatable {
  /// How long the leading fade takes to come in.
  public static let edgeFadeBeat: Double = 0.3

  public let cycleDuration: Double
  /// The line's horizontal offset in points.
  public let offset: MarqueeKeyframeTrack
  /// The opacity of an opaque cover over the leading fade: 1 hides the fade, 0 shows it.
  public let leadingEdgeCover: MarqueeKeyframeTrack

  public func offset(atElapsed elapsed: Double) -> Double {
    offset.value(atFraction: fraction(atElapsed: elapsed))
  }

  public func leadingEdgeCover(atElapsed elapsed: Double) -> Double {
    leadingEdgeCover.value(atFraction: fraction(atElapsed: elapsed))
  }

  private func fraction(atElapsed elapsed: Double) -> Double {
    guard elapsed > 0, cycleDuration > 0 else { return 0 }
    return elapsed.truncatingRemainder(dividingBy: cycleDuration) / cycleDuration
  }
}

extension MarqueeTextGeometry {
  /// The repeating loop for a line that travels `distance` points, or nil when there is nothing to
  /// travel.
  public static func loopTimeline(
    distance: CGFloat,
    pointsPerSecond: CGFloat
  ) -> MarqueeLoopTimeline? {
    guard distance.isFinite, distance > 0 else { return nil }

    let beat = MarqueeLoopTimeline.edgeFadeBeat
    let travel = travelDuration(distance: distance, pointsPerSecond: pointsPerSecond)
    let cycle = dwellSeconds + travel
    let setsOff = dwellSeconds / cycle

    // Convert the two ends of the empty window to times on the slowing travel curve.
    func timeWithRemainingDistance(_ remaining: CGFloat) -> Double {
      let progress = travelCurve.inverse.value(at: max(0, 1 - Double(remaining / distance)))
      return (dwellSeconds + travel * progress) / cycle
    }
    let tailLeaves = timeWithRemainingDistance(loopGap)
    let prefixEnters = timeWithRemainingDistance(defaultEdgeFadeWidth)
    let fadeIn = min((dwellSeconds + beat) / cycle, tailLeaves)

    return MarqueeLoopTimeline(
      cycleDuration: cycle,
      offset: MarqueeKeyframeTrack(
        keyTimes: [0, setsOff, 1],
        values: [0, 0, -Double(distance)],
        segments: [.linear, .travel]
      ),
      leadingEdgeCover: MarqueeKeyframeTrack(
        keyTimes: [0, setsOff, fadeIn, tailLeaves, prefixEnters, 1],
        values: [1, 1, 0, 0, 1, 1],
        segments: [.linear, .fade, .linear, .fade, .linear]
      )
    )
  }
}
