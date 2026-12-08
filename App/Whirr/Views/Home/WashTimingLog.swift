import CoreSupport
import Foundation
import os

/// Debug-level timings for how cover washes reach a screen: the page's batched preload, each card
/// request, where the service found each answer, and each publication. A line costs a flag check
/// unless the log is being streamed (`log stream --level debug`, category `WashTiming`). Counts,
/// milliseconds and a per-provider tag only: never an item id or title.
nonisolated enum WashTimingLog {
  private static let log = CoreLogging.logger(category: "WashTiming")
  /// The same category as an `OSLog`, which can say whether debug messages are being collected.
  private static let gate = OSLog(subsystem: CoreLogging.subsystem, category: "WashTiming")

  static func milliseconds(since start: ContinuousClock.Instant) -> Int {
    let elapsed = start.duration(to: .now).components
    return Int(elapsed.seconds) * 1000 + Int(elapsed.attoseconds / 1_000_000_000_000_000)
  }

  /// One line of `event` and its fields, all counts, milliseconds or flags, so the whole line is
  /// public. `owner` tags the provider the line belongs to.
  static func note(_ event: String, owner: AnyObject? = nil, _ fields: (String, Any)...) {
    guard gate.isEnabled(type: .debug) else { return }
    let prefix = owner.map { "p=\(tag($0)) " } ?? ""
    let body = fields.map { "\($0.0)=\($0.1)" }.joined(separator: " ")
    log.debug("\(prefix + event + " " + body, privacy: .public)")
  }

  /// A short tag that tells one screen's provider from another's in the same stream.
  static func tag(_ object: AnyObject) -> String {
    String(UInt(bitPattern: ObjectIdentifier(object).hashValue) & 0xFFFF, radix: 16)
  }
}
