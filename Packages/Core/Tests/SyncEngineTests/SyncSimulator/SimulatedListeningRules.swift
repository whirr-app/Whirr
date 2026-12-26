/// SIM-R4 and SIM-R5. The server keeps one listening total for its user, whatever the book, so these
/// look at all of them together.
enum SimulatedListeningRules {
  static func check(total: Double, reported: Double) throws {
    guard total > reported + 0.5 else { return }
    throw SimulationFailure(
      rule: .neverCountedTwice, detail: "the server counted \(total) s of the \(reported) s devices reported")
  }

  /// - Parameter isExcused: some listening waits for an answer, or was given up by one.
  /// - Returns: how many times SIM-R5 needed an exemption.
  static func checkSettled(total: Double, log: SimulatedListeningLog, isExcused: Bool) throws -> Int {
    guard total <= log.committed + 0.5 else {
      throw SimulationFailure(
        rule: .neverCountedTwice, detail: "the server counted \(total) s of the \(log.committed) s saved")
    }
    let lost = log.lostWithSession > 0 ? 1 : 0
    if isExcused { return lost + 1 }
    guard total < log.committed - log.lostWithSession - 0.5 else { return lost }
    throw SimulationFailure(
      rule: .neverLost,
      detail:
        "the server counted \(total) s; devices saved \(log.committed) s and lost \(log.lostWithSession) s with a session"
    )
  }
}
