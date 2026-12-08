import Foundation

/// One stretch of a night as Health records it, reduced to what sleep rewind needs.
public struct SleepInterval: Sendable, Equatable {
  public enum Kind: Sendable, Equatable {
    /// Any asleep stage: core, deep, REM or unspecified.
    case asleep
    case awake
    /// Bedtime from a schedule, not sleep. Sleep rewind ignores it.
    case inBed
  }

  public let start: Date
  public let end: Date
  public let kind: Kind

  public init(start: Date, end: Date, kind: Kind) {
    self.start = start
    self.end = end
    self.kind = kind
  }
}

/// Read-only access to the listener's sleep, implemented by the App over HealthKit. Intervals are
/// held in memory for one resolve, or for Settings' yes-or-no recent-sleep answer, and never
/// persisted, logged or sent anywhere (SECURITY.md).
public protocol SleepDataReading: Sendable {
  /// Whether this device can hold sleep data at all; false on a Mac running the iPad app.
  var isAvailable: Bool { get }
  /// Sleep intervals overlapping `window`, from any source. Empty when unavailable, denied or
  /// locked: a denial cannot be told apart from no data.
  func sleepIntervals(in window: DateInterval) async -> [SleepInterval]
  /// Asks for read access to sleep analysis. Returns once the system sheet is dismissed.
  func requestAccess() async
  /// Yields whenever sleep data may have changed while the app runs, typically the Watch's night
  /// arriving after the first morning open. Finishes when the reader cannot observe.
  func sleepDataChanges() -> AsyncStream<Void>
}

/// The reader where nothing is composed: tests, previews and devices without Health.
public struct NoOpSleepDataReading: SleepDataReading {
  public init() {}
  public var isAvailable: Bool { false }
  public func sleepIntervals(in window: DateInterval) async -> [SleepInterval] { [] }
  public func requestAccess() async {}
  public func sleepDataChanges() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
}
