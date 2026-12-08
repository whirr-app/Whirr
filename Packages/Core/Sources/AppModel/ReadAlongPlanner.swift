import AdSkip

/// Back-to-back transcription windows fetched in one transcriber call.
public struct ReadAlongBurst: Sendable, Equatable {
  /// Back-to-back windows, earliest first; never empty.
  public let windows: [TimeSpan]

  init(windows: [TimeSpan]) {
    precondition(windows.isEmpty == false)
    self.windows = windows
  }

  public var span: TimeSpan { TimeSpan(start: windows[0].start, end: windows[windows.count - 1].end) }

  /// The words whose start lies in `window` (half-open `[start, end)`), in order.
  public static func words(_ words: [TranscriptWord], in window: TimeSpan) -> [TranscriptWord] {
    words.filter { $0.start >= window.start && $0.start < window.end }
  }
}

/// Decides the next transcription burst from the playhead, rate and timeline (read-along plan
/// §4.2). All times are book seconds. Pure.
public struct ReadAlongPlanner: Sendable, Equatable {
  public static let windowWallSeconds: Double = 60
  public static let burstWindows = 5
  public static let refillWallSeconds: Double = 60
  public static let missesUntilLost = 3
  private static let shortestWindow: Double = 1

  private var singleWindowNext = true
  private var misses = 0

  public init() {}

  /// Book seconds per window at `rate`: at least a minute of wall time.
  public static func windowLength(rate: Double) -> Double {
    windowWallSeconds * max(1, rate)
  }

  /// The next burst, or nil when coverage reaches the refill lead past `playhead`, or nothing is
  /// left before `bookEnd`. Starts where the covered stretch at the playhead ends, else at the
  /// playhead. The first burst after `init` or `restart()` is one window. Only a returned burst
  /// consumes that state.
  public mutating func nextBurst(
    playhead: Double, rate: Double, timeline: ReadAlongTimeline, bookEnd: Double
  ) -> ReadAlongBurst? {
    let covered = timeline.coveredThrough(from: playhead)
    if let covered, covered - playhead >= Self.refillWallSeconds * max(1, rate) { return nil }
    let length = Self.windowLength(rate: rate)
    var start = covered ?? playhead
    var windows: [TimeSpan] = []
    for _ in 0..<(singleWindowNext ? 1 : Self.burstWindows) {
      let end = min(start + length, bookEnd)
      guard end - start >= Self.shortestWindow else { break }
      windows.append(TimeSpan(start: start, end: end))
      start = end
    }
    guard windows.isEmpty == false else { return nil }
    singleWindowNext = false
    return ReadAlongBurst(windows: windows)
  }

  /// Following starts again here: the next burst is a single window and the miss count resets.
  public mutating func restart() {
    singleWindowNext = true
    misses = 0
  }

  /// Records one window's outcome. Returns true when this miss makes `missesUntilLost`
  /// consecutive misses. A match resets the count.
  public mutating func record(windowMatched: Bool) -> Bool {
    guard windowMatched == false else {
      misses = 0
      return false
    }
    misses += 1
    return misses >= Self.missesUntilLost
  }
}
