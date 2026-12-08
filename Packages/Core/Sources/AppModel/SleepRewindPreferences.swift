import Foundation
import Persistence

/// The book whose last stretch might have played on after the listener fell asleep, kept across a
/// cold launch until the offer is made, declined or overtaken.
public struct SleepRewindCandidate: Sendable, Equatable, Codable {
  public let itemID: String
  /// When the stretch stopped.
  public let closedAt: Date
  /// Book seconds where the book first played again after `closedAt`, or nil until it has.
  public internal(set) var resumedFrom: Double?
  /// Listening credited to the book since `closedAt`.
  public internal(set) var listenedSince: Double

  public init(
    itemID: String, closedAt: Date, resumedFrom: Double? = nil, listenedSince: Double = 0
  ) {
    self.itemID = itemID
    self.closedAt = closedAt
    self.resumedFrom = resumedFrom
    self.listenedSince = listenedSince
  }

  /// Whether `other` is the same night, whatever has been played since.
  func isSameNight(as other: SleepRewindCandidate) -> Bool {
    itemID == other.itemID && closedAt == other.closedAt
  }

  private enum CodingKeys: String, CodingKey { case itemID, closedAt, resumedFrom, listenedSince }

  /// A candidate stored before revision 5 has neither play field.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    itemID = try container.decode(String.self, forKey: .itemID)
    closedAt = try container.decode(Date.self, forKey: .closedAt)
    resumedFrom = try container.decodeIfPresent(Double.self, forKey: .resumedFrom)
    listenedSince = try container.decodeIfPresent(Double.self, forKey: .listenedSince) ?? 0
  }
}

/// Sleep rewind's device-local state. The App implements it over `UserDefaults`; it is not synced
/// to iCloud, because Health access is granted per device.
public protocol SleepRewindPreferences: AnyObject, Sendable {
  var isEnabled: Bool { get set }
  var candidate: SleepRewindCandidate? { get set }
}

/// Holds the values in memory, for tests and graphs with nothing composed.
public final class InMemorySleepRewindPreferences: SleepRewindPreferences, @unchecked Sendable {
  private let lock = NSLock()
  private var enabled: Bool
  private var storedCandidate: SleepRewindCandidate?

  public init(isEnabled: Bool = false, candidate: SleepRewindCandidate? = nil) {
    enabled = isEnabled
    storedCandidate = candidate
  }

  public var isEnabled: Bool {
    get { lock.withLock { enabled } }
    set { lock.withLock { enabled = newValue } }
  }

  public var candidate: SleepRewindCandidate? {
    get { lock.withLock { storedCandidate } }
    set { lock.withLock { storedCandidate = newValue } }
  }
}

/// Everything sleep rewind needs from below and from the App, composed once per account graph.
public struct SleepRewindDependencies: Sendable {
  public let traceStore: any ListeningTraceStoring
  public let sleepData: any SleepDataReading
  public let preferences: any SleepRewindPreferences

  public init(
    traceStore: any ListeningTraceStoring, sleepData: any SleepDataReading,
    preferences: any SleepRewindPreferences
  ) {
    self.traceStore = traceStore
    self.sleepData = sleepData
    self.preferences = preferences
  }

  /// Nothing recorded, nothing read: the setup and removal graphs, tests and previews.
  public static var inert: SleepRewindDependencies {
    SleepRewindDependencies(
      traceStore: NoOpListeningTraceStore(), sleepData: NoOpSleepDataReading(),
      preferences: InMemorySleepRewindPreferences())
  }
}
