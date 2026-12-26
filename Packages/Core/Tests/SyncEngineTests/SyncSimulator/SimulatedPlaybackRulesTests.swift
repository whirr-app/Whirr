import Testing

@testable import SyncEngine

/// The two playback rules on their own. A history that breaks one belongs with the fix it needs.
@Suite("Sync simulator playback rules")
struct SimulatedPlaybackRulesTests {
  private static let sync = SimulatedRequest(
    device: 0, route: .sync, method: "POST", path: "/api/session/s/sync", body: "{}", status: 200,
    reachedServer: true)

  @Test func playMustStartWhereTheDeviceShows() throws {
    #expect(throws: SimulationFailure.self) {
      try SimulatedPlaybackRules.check(SimulatedStart(device: 0, shown: 5062, started: 90, serverPlace: nil))
    }
    #expect(
      try SimulatedPlaybackRules.check(SimulatedStart(device: 0, shown: 90, started: 90.5, serverPlace: nil))
        == false)
  }

  @Test func aStreamMayStartAtTheServersPlace() throws {
    #expect(try SimulatedPlaybackRules.check(SimulatedStart(device: 0, shown: 90, started: 5062, serverPlace: 5062)))
    #expect(throws: SimulationFailure.self) {
      try SimulatedPlaybackRules.check(SimulatedStart(device: 0, shown: 90, started: 300, serverPlace: 5062))
    }
  }

  @Test func playingOnlineMustKeepSyncing() throws {
    var rules = SimulatedPlaybackRules()
    #expect(throws: SimulationFailure.self) {
      for _ in 0..<8 { _ = try hear(&rules) }
    }
  }

  @Test(arguments: [Self.sync, failed(.sync)])
  func anAnswerOrAFailureEndsTheSilence(_ request: SimulatedRequest) throws {
    var rules = SimulatedPlaybackRules()
    for _ in 0..<4 {
      for _ in 0..<5 { _ = try hear(&rules) }
      rules.note([request])
    }
  }

  @Test func offlineOrRetryingIsNotSilence() throws {
    var rules = SimulatedPlaybackRules()
    var retrying = SimulatedDeviceState()
    retrying.queued = [.init(kind: "sessionSync", state: .retryWaiting)]
    for _ in 0..<20 {
      #expect(try hear(&rules, isOnline: false) == false)
      #expect(try hear(&rules, state: [retrying]))
    }
  }

  private static func failed(_ route: SimulatedRoute) -> SimulatedRequest {
    SimulatedRequest(
      device: 0, route: route, method: "POST", path: "/", body: "", status: nil, reachedServer: false)
  }

  private func hear(
    _ rules: inout SimulatedPlaybackRules, isOnline: Bool = true, state: [SimulatedDeviceState] = []
  ) throws -> Bool {
    try rules.hear(SimulatedDevice.tick, on: 0, isOnline: isOnline, state: state, sentAnything: false)
  }
}
