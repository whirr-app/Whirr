import Foundation

/// Listen from here's probe loop as a pure state machine: probe at a
/// guess, see which book words the probe heard, correct the guess by the distance to the target at
/// the narrator's measured rate, and stop when a probe covers the target.
public struct ListenFromHereSearch: Sendable, Equatable {
  /// Seconds transcribed per probe.
  public static let probeSeconds: Double = 30
  /// Probes before giving up.
  public static let budget = 4
  /// Where a probe that heard nothing moves next.
  public static let missStep: Double = 45
  /// Words per second assumed when a probe is too short to measure.
  public static let fallbackRate = 2.5

  public enum Step: Sendable, Equatable {
    /// Transcribe `probeSeconds` from this book time.
    case probe(start: Double)
    /// Play from this book time.
    case found(Double)
    /// The budget is spent.
    case exhausted
  }

  public let target: Int
  public let duration: Double
  public private(set) var probesUsed = 0
  /// Where the next probe starts.
  public private(set) var nextStart: Double
  /// Probes stay inside the paired chapter until one matches.
  private var clamp: ClosedRange<Double>?

  public init(target: Int, guess: PickUpFirstGuess.Guess, duration: Double) {
    self.target = target
    self.duration = max(0, duration)
    clamp = guess.chapterSpan
    nextStart = 0
    nextStart = start(centredOn: guess.time)
  }

  /// What to do first.
  public var firstStep: Step { .probe(start: nextStart) }

  /// The probe at `nextStart` returned `match` (nil: nothing matched). Returns what to do next.
  public mutating func record(_ match: BookTextMatch?) -> Step {
    probesUsed += 1
    if let match {
      clamp = nil
      if let time = match.time(ofBookWord: target) { return .found(time) }
      let anchor = target > match.landing ? match.landing : match.first
      guard let anchorTime = match.time(ofBookWord: anchor) else { return next(nil) }
      let rate = match.wordsPerSecond ?? Self.fallbackRate
      return next(anchorTime + Double(target - anchor) / rate)
    }
    return next(nil)
  }

  private mutating func next(_ predicted: Double?) -> Step {
    guard probesUsed < Self.budget else { return .exhausted }
    let previous = nextStart
    if let predicted {
      nextStart = start(centredOn: predicted)
    } else {
      // Nothing heard: front matter, an introduction, music. Step on, or back near the end.
      let forward = previous + Self.probeSeconds + Self.missStep <= duration
      nextStart = clamped(previous + (forward ? Self.missStep : -Self.missStep))
    }
    return .probe(start: nextStart)
  }

  /// A probe start that puts `time` mid-probe.
  private func start(centredOn time: Double) -> Double {
    clamped(time - Self.probeSeconds / 2)
  }

  private func clamped(_ start: Double) -> Double {
    var lower = 0.0
    var upper = max(0, duration - Self.probeSeconds)
    if let clamp {
      lower = max(lower, clamp.lowerBound)
      upper = max(lower, min(upper, clamp.upperBound - Self.probeSeconds))
    }
    return min(max(start, lower), upper)
  }
}
