import Foundation

/// How much the simulators do in an ordinary run. Hand-written histories and saved regressions always
/// run. Random histories, repeats and shrinking are cut to a sample, because the whole set doubles the
/// Core run. `WHIRR_SIM_FULL=1` runs all of it; `docs/TESTING.md` says when to.
enum SimulatorEffort {
  static let isFull = ProcessInfo.processInfo.environment["WHIRR_SIM_FULL"] == "1"

  static func seeds(_ full: ClosedRange<UInt64>, everyday count: UInt64) -> ClosedRange<UInt64> {
    isFull ? full : full.lowerBound...(full.lowerBound + count - 1)
  }
}
