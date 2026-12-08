import Foundation

/// One transfer's speed, derived from byte counts sampled over time, since nothing stores when a
/// byte arrived. Silent for the first three seconds, then the warm-up's mean rate, smoothed
/// exponentially from there so one slow second does not swing the number.
///
/// A gap over five seconds, or fewer bytes than last time, starts again: the app was suspended
/// (bytes jump on resume) or the transfer restarted, and either would show an absurd speed.
struct DownloadRateEstimator: Sendable, Equatable {
  static let warmUp: TimeInterval = 3
  static let maximumGap: TimeInterval = 5
  /// The smoothing time constant: a sample `dt` seconds after the last carries
  /// `1 - e^(-dt / smoothing)` of the weight.
  static let smoothing: TimeInterval = 3

  private struct Sample: Sendable, Equatable {
    let bytes: Int64
    let time: TimeInterval
  }

  private var anchor: Sample?
  private var last: Sample?
  private var smoothed: Double?

  var bytesPerSecond: Double? { smoothed }

  mutating func record(bytes: Int64, at time: TimeInterval) {
    let sample = Sample(bytes: bytes, time: time)
    guard let anchor, let last else { return restart(at: sample) }
    let interval = time - last.time
    guard interval > 0 else { return }
    guard interval <= Self.maximumGap, bytes >= last.bytes else { return restart(at: sample) }
    self.last = sample
    if let smoothed {
      let instant = Double(bytes - last.bytes) / interval
      let weight = 1 - exp(-interval / Self.smoothing)
      self.smoothed = smoothed + weight * (instant - smoothed)
    } else if time - anchor.time >= Self.warmUp {
      smoothed = Double(bytes - anchor.bytes) / (time - anchor.time)
    }
  }

  private mutating func restart(at sample: Sample) {
    anchor = sample
    last = sample
    smoothed = nil
  }
}
