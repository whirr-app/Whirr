/// Why a recompute is owed, and what each reason lets run ahead of it.
extension AdSkipCoordinator {

  /// What the next recompute is owed to, in rising order. A reason only ever raises it
  /// (`oweRecompute`), a finished recompute clears it, and the overnight expiry takes away only the
  /// listener's claim (`dropListenerRecomputeClaim`).
  enum PendingRecompute: Int, Comparable {
    case notOwed
    /// Owed only to decodes stored since the last recompute. Ranges for already-analysed rows
    /// cannot have changed, so a transcription need not wait for it and Check Now may retire.
    case decodesOnly
    /// Owed for anything more than decodes; runs only while analysis may.
    case owed
    /// Owed to the listener, an Undo, a mark or Forget Learned Ads: runs whatever the power state.
    case listener

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
  }

  /// Owes a recompute for `reason`, keeping any higher claim: a decode leaves a recompute owed for
  /// more as it is, and anything more than a decode ends decodes-only.
  func oweRecompute(_ reason: PendingRecompute = .owed) {
    pendingRecompute = max(pendingRecompute, reason)
  }

  /// The overnight expiry stops the listener's recompute, which then waits as any other does.
  func dropListenerRecomputeClaim() {
    if pendingRecompute == .listener { pendingRecompute = .owed }
  }

  var isRecomputePending: Bool { pendingRecompute != .notOwed }

  /// For tests.
  var isRecomputeOwedOnlyToDecodes: Bool { pendingRecompute == .decodesOnly }

  var isListenerRecomputeOwed: Bool { pendingRecompute == .listener }
}
