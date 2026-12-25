import Foundation

/// What a transcript session's feed does next. Pure, so
/// the decisions are tested apart from the analyser.
///
/// The feed stays `leadSeconds` ahead of what the analyser has finalised: enough to keep it busy,
/// little enough that a hold idles it within about two seconds and a checkpoint discards at most
/// one lead. With a full lead queued and nothing final for `stallSeconds`, the lead widens by one.
/// Some shows hold back final results for longer than 30 s, and every stall idles the analyser
/// for the whole wait: measured on a Mac, 60 s and 0.5 s finished those shows 3–15% sooner than
/// 30 s and 2 s with the same words, and left the rest unchanged.
nonisolated struct TranscriptFeedPacer: Sendable {
  enum Decision: Sendable, Equatable {
    /// Hand the analyser the next read.
    case feed
    /// A full lead is queued: wait for final results.
    case waitForProgress
    /// The coordinator holds the session: feed nothing.
    case hold
  }

  let leadSeconds: Double
  let stallSeconds: Double

  private(set) var stalls = 0
  private var extraLead: Double = 0
  private var lastFinalized: Double = 0
  private var lastProgressAt: Double?

  init(leadSeconds: Double = 60, stallSeconds: Double = 0.5) {
    self.leadSeconds = leadSeconds
    self.stallSeconds = stallSeconds
  }

  /// `fed` and `finalized` are file seconds; `now` is seconds since the session started.
  mutating func decide(at now: Double, fed: Double, finalized: Double, isHeld: Bool) -> Decision {
    if isHeld {
      // Time held is not time stalled.
      lastProgressAt = nil
      return .hold
    }
    if finalized > lastFinalized || lastProgressAt == nil {
      lastFinalized = max(lastFinalized, finalized)
      lastProgressAt = now
    }
    if fed - finalized < leadSeconds + extraLead { return .feed }
    if let lastProgressAt, now - lastProgressAt >= stallSeconds {
      stalls += 1
      extraLead += leadSeconds
      self.lastProgressAt = now
      return .feed
    }
    return .waitForProgress
  }
}
