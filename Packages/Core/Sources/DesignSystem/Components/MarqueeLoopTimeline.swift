import SwiftUI

/// One property's keyframes across a marquee cycle, in the shape Core Animation plays them: key
/// times as fractions of the cycle, a value at each, and the curve of each segment between them.
/// Two equal key times make an unanimated jump.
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
/// The cycle is the one `MarqueeText` has always shown: dwell at the start with the prefix clear,
/// travel left by the loop distance on `travelCurve` while the leading fade comes in over a beat,
/// then jump back unseen to where the copy sits and clear the fade over a beat. The keyframes start
/// one beat into the dwell so the clearing beat ends the cycle rather than starting it, and the
/// animation is delayed by that beat with its first value held, so the first dwell is as long as
/// every other and shows no fade.
public struct MarqueeLoopTimeline: Sendable, Equatable {
  /// How long the leading fade takes to come in or clear.
  public static let edgeFadeBeat: Double = 0.3

  public let cycleDuration: Double
  /// The line's horizontal offset in points.
  public let offset: MarqueeKeyframeTrack
  /// The opacity of an opaque cover over the leading fade: 1 hides the fade, 0 shows it.
  public let leadingEdgeCover: MarqueeKeyframeTrack

  /// How long after the loop is added before its keyframes start; the first value holds until then.
  public var startDelay: Double { Self.edgeFadeBeat }

  public func offset(atElapsed elapsed: Double) -> Double {
    offset.value(atFraction: fraction(atElapsed: elapsed))
  }

  public func leadingEdgeCover(atElapsed elapsed: Double) -> Double {
    leadingEdgeCover.value(atFraction: fraction(atElapsed: elapsed))
  }

  private func fraction(atElapsed elapsed: Double) -> Double {
    let animationTime = elapsed - startDelay
    guard animationTime > 0, cycleDuration > 0 else { return 0 }
    return animationTime.truncatingRemainder(dividingBy: cycleDuration) / cycleDuration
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
    let setsOff = (dwellSeconds - beat) / cycle
    let fadeIn = dwellSeconds / cycle
    let arrives = (cycle - beat) / cycle

    return MarqueeLoopTimeline(
      cycleDuration: cycle,
      offset: MarqueeKeyframeTrack(
        keyTimes: [0, setsOff, arrives, arrives, 1],
        values: [0, 0, -Double(distance), 0, 0],
        segments: [.linear, .travel, .linear, .linear]
      ),
      leadingEdgeCover: MarqueeKeyframeTrack(
        keyTimes: [0, setsOff, fadeIn, arrives, 1],
        values: [1, 1, 0, 0, 1],
        segments: [.linear, .fade, .linear, .fade]
      )
    )
  }
}
