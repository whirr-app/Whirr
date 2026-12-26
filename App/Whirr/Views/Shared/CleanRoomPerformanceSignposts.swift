import os

nonisolated enum CleanRoomPerformanceSignposts {
  private static let signposter = OSSignposter(
    subsystem: "com.remoteconcern.whirr", category: .pointsOfInterest)

  static func withInterval<Result>(
    _ name: StaticString, operation: () throws -> Result
  ) rethrows -> Result {
    guard signposter.isEnabled else { return try operation() }
    return try signposter.withIntervalSignpost(name, around: operation)
  }

  static func beginInterval(_ name: StaticString, object: AnyObject) -> OSSignpostIntervalState? {
    guard signposter.isEnabled else { return nil }
    return signposter.beginInterval(name, id: signposter.makeSignpostID(from: object))
  }

  /// For overlapping intervals with no object to key on. `note` is a literal by type, so it cannot
  /// carry a name, id or query into a trace.
  static func beginInterval(_ name: StaticString, note: StaticString) -> OSSignpostIntervalState? {
    guard signposter.isEnabled else { return nil }
    return signposter.beginInterval(
      name, id: signposter.makeSignpostID(), "\(note.description, privacy: .public)")
  }

  static func endInterval(_ name: StaticString, state: OSSignpostIntervalState?) {
    guard let state else { return }
    signposter.endInterval(name, state)
  }
}
