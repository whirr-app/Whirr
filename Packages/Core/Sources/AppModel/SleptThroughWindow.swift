import Foundation
import Persistence

/// The stretch of book the slept-through sheet transcribes, around where sleep rewind lands.
/// Pure, and a snapshot: it outlives the offer it came from.
public struct SleptThroughWindow: Sendable, Equatable {
  /// Book seconds of text before and after the onset. What the listener remembers comes
  /// before the onset, and Health tends to place it late.
  public static let before: Double = 420
  public static let after: Double = 180

  public let itemID: String
  /// The text's end, in book seconds: the onset plus `after`, no later than the stretch's end (its
  /// last trace sample). A backward seek after the onset can put the stretch's end before
  /// `onsetPosition`; `end` is still past `landing`, since the offer needs `minimumSkip` back from a
  /// position within `positionTolerance` of it.
  public let end: Double
  /// How far before `end` to transcribe on open: back to `before` ahead of the onset, never before
  /// 0, and never past `landing`, which a fast rate can put further back than `before`.
  public let reach: Double
  /// Where the sheet opens and Play from There lands: the target's position.
  public let landing: Double
  public let onset: Date
  public let onsetPosition: Double
  /// Show Later's limit: the stretch's end, capped at `end + LookBackPlan.maximumReach`.
  public let laterLimit: Double

  private let runs: [SleepRewindResolver.Run]
  private let onsetRun: Int

  init?(target: SleepRewindTarget, stretch: [SleepRewindResolver.Run]) {
    guard let stretchEnd = stretch.last?.samples.last?.position else { return nil }
    let end = min(target.onsetPosition + Self.after, stretchEnd)
    let start = max(0, min(target.onsetPosition - Self.before, target.position))
    itemID = target.itemID
    self.end = end
    reach = end - start
    landing = target.position
    onset = target.onset
    onsetPosition = target.onsetPosition
    laterLimit = min(stretchEnd, end + LookBackPlan.maximumReach)
    runs = stretch
    onsetRun = SleepRewindResolver.onsetRunIndex(in: stretch, onset: target.onset)
  }

  /// The clock time at which `position` played, or nil when the trace does not place it.
  ///
  /// A search, not an inverse: a break includes a backward seek, so positions repeat. It tries the
  /// run holding the onset and those after it, in order, then the runs before it, newest first.
  public func clockTime(at position: Double) -> Date? {
    let order = runs[onsetRun...] + runs[..<onsetRun].reversed()
    for run in order {
      if let time = run.time(reaching: position) { return time }
    }
    return nil
  }
}
