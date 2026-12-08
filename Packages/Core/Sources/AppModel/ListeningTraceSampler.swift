import Foundation
import Persistence
import PlayerCore

/// Decides what sleep rewind's listening trace records from each progress event of the loaded
/// item. Pure: it returns the samples to write and never
/// writes them.
///
/// A *run* is continuous playback, sampled every 15 s of clock time, so positions between two of
/// its samples can be interpolated. A *stretch* is consecutive runs joined only by breaks.
/// - A seek, a playing tick the reducer credited no listening (its verdict that the position
///   jumped, already net of Trim Silences cuts), or a rate change **breaks** the run: it closes
///   with `.break` and the next playing tick opens a new one in the same stretch.
/// - A pause, the end, idle, a failure, a sleep timer or another item **stops** it: the run closes
///   with `.stop` and the stretch ends.
/// - Buffering, stalls, preparing and ready do neither, so a streamed book that stalls stays one
///   run.
struct ListeningTraceSampler {
  /// One progress event, as the trace needs it.
  struct Input: Equatable {
    var itemID: String
    var episodeID: String?
    var phase: PlayerPhase
    var position: Double
    var listenedDelta: Double
    var sleepTimerExpired: Bool
    var rate: Double
    var now: Date
  }

  /// A stretch that has stopped: what the offer model arms from.
  struct StretchEnd: Equatable {
    var itemID: String
    var endedAt: Date
    /// Listening credited across the stretch's runs.
    var playedSeconds: Double
  }

  struct Step: Equatable {
    var samples: [ListeningTraceSample] = []
    var stretchEnd: StretchEnd?
  }

  static let sampleInterval: TimeInterval = 15

  private struct Run {
    var runId: Int64
    var lastSampleAt: Date
    var lastObservedAt: Date
    var lastObservedPosition: Double
  }

  private struct Stretch {
    var itemID: String
    var playedSeconds: Double
    var run: Run?
  }

  private var stretch: Stretch?
  private var lastRate: Double?
  private var lastRunId: Int64 = 0

  /// Forgets everything without writing, for when the setting goes off.
  mutating func reset() {
    stretch = nil
    lastRate = nil
  }

  mutating func ingest(_ input: Input) -> Step {
    var step = Step()
    let rateChanged = lastRate.map { $0 != input.rate } ?? false
    lastRate = input.rate

    if let current = stretch, input.episodeID != nil || current.itemID != input.itemID {
      stop(
        at: current.run?.lastObservedAt ?? input.now, position: current.run?.lastObservedPosition,
        into: &step)
    }
    guard input.episodeID == nil else { return step }

    if input.sleepTimerExpired || Self.isStop(input.phase) {
      stop(at: input.now, position: input.position, into: &step)
      return step
    }
    switch input.phase {
    case .seeking:
      breakRun(into: &step)
    case .playing where input.listenedDelta <= 0:
      breakRun(into: &step)
    case .playing:
      if rateChanged { breakRun(into: &step) }
      play(input, into: &step)
    default:
      break
    }
    return step
  }

  private static func isStop(_ phase: PlayerPhase) -> Bool {
    switch phase {
    case .paused, .ended, .idle, .failed: true
    case .preparing, .buffering, .ready, .playing, .seeking, .stalled: false
    }
  }

  private mutating func play(_ input: Input, into step: inout Step) {
    var current = stretch ?? Stretch(itemID: input.itemID, playedSeconds: 0, run: nil)
    current.playedSeconds += input.listenedDelta
    if var run = current.run {
      if input.now.timeIntervalSince(run.lastSampleAt) >= Self.sampleInterval {
        step.samples.append(sample(input.itemID, run.runId, input.now, input.position))
        run.lastSampleAt = input.now
      }
      run.lastObservedAt = input.now
      run.lastObservedPosition = input.position
      current.run = run
    } else {
      let runId = nextRunId(at: input.now)
      step.samples.append(sample(input.itemID, runId, input.now, input.position))
      current.run = Run(
        runId: runId, lastSampleAt: input.now, lastObservedAt: input.now,
        lastObservedPosition: input.position)
    }
    stretch = current
  }

  /// Closes the open run where it was last heard; the stretch stays open for the next run.
  private mutating func breakRun(into step: inout Step) {
    guard var current = stretch, let run = current.run else { return }
    step.samples.append(
      sample(current.itemID, run.runId, run.lastObservedAt, run.lastObservedPosition, .break))
    current.run = nil
    stretch = current
  }

  /// Ends the stretch. An open run closes with `.stop`; when a break already closed the last run,
  /// a one-sample run records the stop, so a reader never joins the break to a later stretch.
  private mutating func stop(at now: Date, position: Double?, into step: inout Step) {
    guard let current = stretch else { return }
    stretch = nil
    let runId = current.run?.runId ?? nextRunId(at: now)
    let lastPosition = current.run?.lastObservedPosition
    if let position = position ?? lastPosition {
      step.samples.append(sample(current.itemID, runId, now, position, .stop))
    }
    step.stretchEnd = StretchEnd(
      itemID: current.itemID, endedAt: now, playedSeconds: current.playedSeconds)
  }

  private func sample(
    _ itemID: String, _ runId: Int64, _ at: Date, _ position: Double,
    _ closing: ListeningTraceClosing? = nil
  ) -> ListeningTraceSample {
    ListeningTraceSample(
      itemID: itemID, recordedAt: at, position: position, runId: runId, closing: closing)
  }

  /// Milliseconds since 1970, kept strictly increasing, so ids stay unique across launches.
  private mutating func nextRunId(at now: Date) -> Int64 {
    let candidate = Int64((now.timeIntervalSince1970 * 1000).rounded(.down))
    lastRunId = max(candidate, lastRunId + 1)
    return lastRunId
  }
}
