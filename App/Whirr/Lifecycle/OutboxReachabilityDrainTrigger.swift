import SyncEngine

/// Drains the account's outbox when the server stops being known-unreachable.
///
/// Rows queued offline otherwise wait for the next write, cadence tick or foreground transition,
/// because the drainer keeps no timer (API-CONVENTIONS rules 14 and 20). This reacts to a state
/// change the reachability monitor already publishes, so it is neither a timer nor a poller.
///
/// It fires on leaving `.unreachable` for either `.unknown` or `.reachable`. A returning network
/// path moves the monitor from `.unreachable(.noNetworkPath)` to `.unknown`, never straight to
/// `.reachable`: that needs a response or a recovery probe, and probes run only in the
/// foreground. A proven server outage leaves `.unreachable` only on a response or a probe.
///
/// The first value the replay-latest stream delivers only seeds the previous state: `.unknown` at
/// launch is not a recovery. Each drain runs in its own task, so cancelling the subscription never
/// cancels a send in flight (an in-flight cancel surfaces as a transport failure and parks the
/// row). Overlapping drains are safe: the keyed drain waits for a running pass and `local-all`
/// coalesces.
nonisolated enum OutboxReachabilityDrainTrigger {
  static func start(
    changes: AsyncStream<ServerReachability>,
    drainOutbox: @escaping @Sendable () async -> Void,
    drainLocalSessionUploads: @escaping @Sendable () async -> Void
  ) -> Task<Void, Never> {
    Task.detached {
      await run(changes: changes) {
        Task.detached {
          await drainOutbox()
          await drainLocalSessionUploads()
        }
      }
    }
  }

  /// Calls `onRecovery` once for each transition out of `.unreachable`, until the stream ends or
  /// the calling task is cancelled.
  static func run(changes: AsyncStream<ServerReachability>, onRecovery: @Sendable () -> Void) async {
    var previous: ServerReachability?
    for await state in changes {
      if let previous, isRecovery(from: previous, to: state) { onRecovery() }
      previous = state
    }
  }

  static func isRecovery(from previous: ServerReachability, to next: ServerReachability) -> Bool {
    guard case .unreachable = previous else { return false }
    if case .unreachable = next { return false }
    return true
  }
}
