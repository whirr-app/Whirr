import Foundation

/// Streaming silence detector that reproduces ffmpeg 8.1.1's
/// `-af silencedetect=noise=-35dB:d=0.3` (with `mono=0`) on decoded float PCM.
///
/// A frame is silent only when every channel's sample has `abs(x) < threshold` (strict). A run of
/// at least `0.3 * sampleRate` consecutive silent frames is a silence: `start` is its first frame,
/// `end` the first non-silent frame after, both divided by the sample rate. End of stream, as in
/// ffmpeg 8.1.1: a qualifying run still open at `finish()` ends at the total frame count over the
/// sample rate; a shorter open run is dropped.
///
/// Only counters and the silences found so far are kept, so memory does not grow with the audio.
public struct SilenceScanner: Sendable {
  /// `-35 dB` as a linear amplitude, about 0.0177828.
  public static let threshold: Double = pow(10.0, -35.0 / 20.0)
  /// Minimum silence length in seconds (ffmpeg's `d=0.3`).
  public static let minimumDuration: Double = 0.3

  private let sampleRate: Double
  private let minimumFrames: Int
  private var frameIndex = 0
  private var runLength = 0
  private var silences: [Silence] = []

  public init(sampleRate: Double) {
    precondition(sampleRate > 0, "sampleRate must be positive")
    self.sampleRate = sampleRate
    self.minimumFrames = max(1, Int((Self.minimumDuration * sampleRate).rounded()))
  }

  /// One buffer of deinterleaved samples; every channel holds the same number of frames.
  public mutating func consume(_ channels: [UnsafeBufferPointer<Float>]) {
    precondition(!channels.isEmpty, "at least one channel is required")
    let count = channels[0].count
    for channel in channels {
      precondition(channel.count == count, "channels must hold the same number of frames")
    }
    var cursor = 0
    while cursor < count {
      if runLength < minimumFrames {
        // No silence can qualify before this window ends. Search backwards:
        // a single loud frame rules out every possible start up to and including
        // that frame. Only the quiet suffix can carry into the next window.
        let end = cursor + min(minimumFrames - runLength, count - cursor)
        var start = end
        while start > cursor && Self.isSilent(channels, at: start - 1) { start -= 1 }
        runLength = start == cursor ? runLength + (end - cursor) : end - start
        cursor = end
      }
      if runLength >= minimumFrames {
        // A confirmed silence needs its exact end, even across buffer boundaries.
        let start = cursor
        while cursor < count && Self.isSilent(channels, at: cursor) { cursor += 1 }
        runLength += cursor - start
        if cursor < count {
          recordSilence(endingAt: frameIndex + cursor)
          cursor += 1
        }
      }
    }
    frameIndex += count
  }

  private static func isSilent(_ channels: [UnsafeBufferPointer<Float>], at frame: Int) -> Bool {
    for channel in channels {
      if !(Double(abs(channel[frame])) < threshold) { return false }
    }
    return true
  }

  private mutating func recordSilence(endingAt end: Int) {
    silences.append(
      Silence(start: Double(end - runLength) / sampleRate, end: Double(end) / sampleRate))
    runLength = 0
  }

  /// Closes any open run and returns all silences in time order.
  public mutating func finish() -> [Silence] {
    if runLength >= minimumFrames { recordSilence(endingAt: frameIndex) }
    runLength = 0
    return silences
  }
}
