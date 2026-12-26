import Persistence

@testable import SyncEngine

/// One Play that had to open a session, as its listener saw it.
struct SimulatedStart: Sendable, Equatable {
  let device: Int
  /// The place on screen when Play was pressed.
  let shown: Double
  let started: Double
  /// The server's place at that moment. Nil for a download, which starts without asking.
  let serverPlace: Double?
}

/// The rules about one device while it plays (SIM-R12 and SIM-R13).
struct SimulatedPlaybackRules {
  /// Two periods. The simulated player moves in ticks, so a deadline is met up to one tick late.
  static let longestSilence = 2 * PlaybackSessionCoordinator.normalCadenceInterval + SimulatedDevice.tick

  /// Seconds each device has played online since it last sent progress, or last had a reason not to.
  private var silence: [Int: Double] = [:]

  /// Returns whether the start needed the exemption for a newer place on the server.
  static func check(_ start: SimulatedStart) throws -> Bool {
    guard abs(start.started - start.shown) > SimulationLedger.tolerance else { return false }
    if let place = start.serverPlace, abs(start.started - place) <= SimulationLedger.tolerance { return true }
    throw SimulationFailure(
      rule: .playStartsWhereShown,
      detail: "device \(start.device) showed \(start.shown) and started at \(start.started)")
  }

  /// Any progress that arrived ends a silence. So does a failure: a retry keeps its own schedule.
  mutating func note(_ requests: some Collection<SimulatedRequest>) {
    for request in requests
    where (request.writesProgress && request.reachedServer) || (request.status ?? 0) / 100 != 2 {
      silence[request.device] = 0
    }
  }

  /// Call after `note`, with the requests of the same step. Returns whether an exemption applied.
  mutating func hear(
    _ seconds: Double, on device: Int, isOnline: Bool, state: [SimulatedDeviceState], sentAnything: Bool
  ) throws -> Bool {
    let isWaiting = state.queued.contains {
      $0.state == .retryWaiting || $0.kind == OutboxOperationKind.progressReset.rawValue
    }
    guard isOnline, isWaiting == false, sentAnything == false else {
      silence[device] = 0
      return isOnline && isWaiting
    }
    silence[device, default: 0] += seconds
    guard silence[device, default: 0] > Self.longestSilence else { return false }
    throw SimulationFailure(
      rule: .playingKeepsSyncing,
      detail: "device \(device) played \(silence[device, default: 0]) s online and sent nothing")
  }

  mutating func stopHearing(_ device: Int) {
    silence[device] = 0
  }
}
