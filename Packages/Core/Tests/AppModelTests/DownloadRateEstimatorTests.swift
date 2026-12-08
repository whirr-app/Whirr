import Foundation
import Testing

@testable import AppModel

/// A transfer's speed, derived from byte counts sampled over time: no rate until three seconds of
/// samples, smoothing afterwards, and a fresh start whenever the samples stop making sense.
@Suite("Download rate estimator")
struct DownloadRateEstimatorTests {
  @Test("reports nothing until three seconds of samples have accumulated")
  func needsAWarmUp() {
    var estimator = DownloadRateEstimator()
    estimator.record(bytes: 0, at: 10)
    estimator.record(bytes: 1_000, at: 11)
    estimator.record(bytes: 2_000, at: 12)
    #expect(estimator.bytesPerSecond == nil)

    estimator.record(bytes: 3_000, at: 13)
    #expect(estimator.bytesPerSecond == 1_000)
  }

  @Test("the first rate is the mean over the warm-up, not the last interval")
  func seedsWithTheWarmUpMean() {
    var estimator = DownloadRateEstimator()
    estimator.record(bytes: 0, at: 0)
    estimator.record(bytes: 2_700, at: 1)
    estimator.record(bytes: 2_800, at: 2)
    estimator.record(bytes: 3_000, at: 3)
    #expect(estimator.bytesPerSecond == 1_000)
  }

  @Test("settles on a new steady speed")
  func settlesOnASteadySpeed() throws {
    var estimator = DownloadRateEstimator()
    var bytes: Int64 = 0
    for second in 0...3 {
      estimator.record(bytes: bytes, at: TimeInterval(second))
      bytes += 1_000
    }
    #expect(estimator.bytesPerSecond == 1_000)

    for second in 4...30 {
      bytes += 4_000
      estimator.record(bytes: bytes, at: TimeInterval(second))
    }
    let rate = try #require(estimator.bytesPerSecond)
    #expect(abs(rate - 4_000) < 10)
  }

  @Test("one slow second moves the rate only part of the way")
  func smoothsASingleDip() throws {
    var estimator = DownloadRateEstimator()
    for second in 0...3 {
      estimator.record(bytes: Int64(second) * 1_000, at: TimeInterval(second))
    }
    estimator.record(bytes: 3_000, at: 4)
    let rate = try #require(estimator.bytesPerSecond)
    #expect(rate > 500 && rate < 1_000)
  }

  @Test("a gap over five seconds starts again, so a resumed app shows no burst")
  func aLongGapResets() {
    var estimator = DownloadRateEstimator()
    for second in 0...3 {
      estimator.record(bytes: Int64(second) * 1_000, at: TimeInterval(second))
    }
    #expect(estimator.bytesPerSecond != nil)

    estimator.record(bytes: 90_000, at: 60)
    #expect(estimator.bytesPerSecond == nil)
  }

  @Test("fewer bytes than before starts again: the transfer restarted")
  func fallingBytesReset() {
    var estimator = DownloadRateEstimator()
    for second in 0...3 {
      estimator.record(bytes: Int64(second) * 1_000, at: TimeInterval(second))
    }
    estimator.record(bytes: 500, at: 4)
    #expect(estimator.bytesPerSecond == nil)
  }

  @Test("a sample at the same instant is ignored")
  func ignoresARepeatedInstant() {
    var estimator = DownloadRateEstimator()
    for second in 0...3 {
      estimator.record(bytes: Int64(second) * 1_000, at: TimeInterval(second))
    }
    estimator.record(bytes: 50_000, at: 3)
    #expect(estimator.bytesPerSecond == 1_000)
  }
}
