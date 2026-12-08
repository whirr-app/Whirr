import Foundation
import Persistence

/// Where sleep rewind offers to play from: a little before the listener fell asleep.
public struct SleepRewindTarget: Sendable, Equatable {
  public let itemID: String
  /// When Health says the listener fell asleep.
  public let onset: Date
  /// Book seconds playing at `onset`, in the run that holds it; in a gap between runs, the earlier
  /// run's last position.
  public let onsetPosition: Double
  /// Book seconds to play from.
  public let position: Double
  /// Book seconds between the current position and `position`.
  public let skippedBack: Double

  public init(
    itemID: String, onset: Date, onsetPosition: Double, position: Double, skippedBack: Double
  ) {
    self.itemID = itemID
    self.onset = onset
    self.onsetPosition = onsetPosition
    self.position = position
    self.skippedBack = skippedBack
  }
}

/// Works out the offer from one book's trace and the night's sleep. Pure.
enum SleepRewindResolver {
  /// How far before onset to land, in clock time.
  static let lead: TimeInterval = 120
  /// An asleep interval counts as onset only with this much asleep in `onsetWindow`.
  static let sustainedSleep: TimeInterval = 10 * 60
  static let onsetWindow: TimeInterval = 20 * 60
  /// The book must still be where the trace left it, give or take this much.
  static let positionTolerance: Double = 60
  /// Nothing is offered for less than this much book time back.
  static let minimumSkip: Double = 120

  /// `resumedFrom` is where the book first played again after the trace, when it has:
  /// the moved-since guard compares it rather than `currentPosition`, which playback has since
  /// carried on, and the skip back is still measured from `currentPosition`.
  static func resolve(
    samples: [ListeningTraceSample], intervals: [SleepInterval], currentPosition: Double,
    resumedFrom: Double? = nil, lead: TimeInterval = lead
  ) -> SleepRewindTarget? {
    guard let stretch = lastStretch(of: samples), let last = stretch.last?.samples.last,
      let first = stretch.first?.samples.first
    else { return nil }
    guard abs((resumedFrom ?? currentPosition) - last.position) <= positionTolerance,
      let onset = onset(in: intervals, from: first.recordedAt, through: last.recordedAt)
    else { return nil }
    let run = stretch[onsetRunIndex(in: stretch, onset: onset)]
    let onsetPosition = run.position(at: onset)
    let position = run.position(at: max(onset.addingTimeInterval(-lead), run.start))
    let skippedBack = currentPosition - position
    guard skippedBack >= minimumSkip else { return nil }
    return SleepRewindTarget(
      itemID: last.itemID, onset: onset, onsetPosition: onsetPosition, position: position,
      skippedBack: skippedBack)
  }

  /// The earliest asleep interval starting within `from...through` that is followed by sustained
  /// sleep. `inBed` and `awake` never count.
  static func onset(in intervals: [SleepInterval], from: Date, through: Date) -> Date? {
    let asleep = intervals.filter { $0.kind == .asleep && $0.end > $0.start }
      .sorted { $0.start < $1.start }
    return asleep.first { candidate in
      guard candidate.start >= from, candidate.start <= through else { return false }
      let windowEnd = candidate.start.addingTimeInterval(onsetWindow)
      return asleepSeconds(in: asleep, from: candidate.start, to: windowEnd) >= sustainedSleep
    }?.start
  }

  /// Seconds covered by any of `intervals` (sorted by start) within `from..<to`, overlaps counted
  /// once.
  private static func asleepSeconds(in intervals: [SleepInterval], from: Date, to: Date) -> TimeInterval {
    var total: TimeInterval = 0
    var coveredUntil = from
    for interval in intervals where interval.end > coveredUntil && interval.start < to {
      let start = max(interval.start, coveredUntil)
      let end = min(interval.end, to)
      guard end > start else { continue }
      total += end.timeIntervalSince(start)
      coveredUntil = end
    }
    return total
  }

  // MARK: - Runs and stretches

  struct Run: Sendable, Equatable {
    var samples: [ListeningTraceSample]
    var start: Date { samples[0].recordedAt }

    /// Linear between samples, clamped to the run's ends.
    func position(at time: Date) -> Double {
      guard let first = samples.first, let last = samples.last else { return 0 }
      if time <= first.recordedAt { return first.position }
      if time >= last.recordedAt { return last.position }
      for (a, b) in zip(samples, samples.dropFirst()) where time <= b.recordedAt {
        let span = b.recordedAt.timeIntervalSince(a.recordedAt)
        guard span > 0 else { return b.position }
        let fraction = time.timeIntervalSince(a.recordedAt) / span
        return a.position + (b.position - a.position) * fraction
      }
      return last.position
    }

    /// The first time this run's interpolated position reaches `position`, or nil when it never
    /// does. A run plays forwards, so its positions do not repeat.
    func time(reaching position: Double) -> Date? {
      guard let first = samples.first else { return nil }
      if samples.count == 1 { return first.position == position ? first.recordedAt : nil }
      for (a, b) in zip(samples, samples.dropFirst())
      where a.position <= position && position <= b.position {
        let span = b.position - a.position
        guard span > 0 else { return a.recordedAt }
        let fraction = (position - a.position) / span
        return a.recordedAt.addingTimeInterval(b.recordedAt.timeIntervalSince(a.recordedAt) * fraction)
      }
      return nil
    }
  }

  /// The index of the run in `stretch` holding `onset`: the last to start at or before it, else
  /// the first. The resolver lands in this run.
  static func onsetRunIndex(in stretch: [Run], onset: Date) -> Int {
    stretch.lastIndex(where: { $0.start <= onset }) ?? 0
  }

  /// The trace's last stretch: the runs, in order, joined only by breaks. A stop or an unclosed
  /// run (the process ended) ends a stretch. `samples` are in recording order, as the store reads
  /// them; a break and the run after it can share a timestamp, so they are not re-sorted.
  static func lastStretch(of samples: [ListeningTraceSample]) -> [Run]? {
    var runs: [Run] = []
    for sample in samples {
      if let index = runs.indices.last, runs[index].samples[0].runId == sample.runId {
        runs[index].samples.append(sample)
      } else {
        runs.append(Run(samples: [sample]))
      }
    }
    var stretch: [Run] = []
    for run in runs {
      if let previous = stretch.last, previous.samples.last?.closing != .break {
        stretch = []
      }
      stretch.append(run)
    }
    return stretch.isEmpty ? nil : stretch
  }
}
