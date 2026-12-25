import Foundation
import WatchProtocol

/// What the paired Watch app last said it can do, whatever account its status report named
/// (ADR 0022). Received copies belong to the Watch install, not an account, so a signed-out Watch,
/// or a phone with no Audiobookshelf account, still learns whether the app can fetch an offered
/// enclosure. One paired Watch app reports at a time, so the record holds one entry; the newest
/// `reportedAt` wins, since application contexts can be replayed out of order.
///
/// It stores capability names and the report's time only. The account-keyed `WatchLinkRecord`
/// still owns the link's health and the Audiobookshelf readiness.
struct WatchAppCapabilityRecord {
  struct Entry: Codable, Equatable {
    let reportedAt: Date
    let capabilities: Set<String>
  }

  private static let key = "watch.app.capabilities.record.v1"

  private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  /// The capabilities from the newest report stored, or nil before any report arrives.
  func load() -> Set<String>? { stored?.capabilities }

  /// Keeps the report when it is newer than the one held, so the second delivery of one report
  /// (the bridge records it, then the setup model on an account match) writes nothing. Returns
  /// whether it was kept.
  @discardableResult
  func record(_ report: WatchStatusReport) -> Bool {
    if let held = stored, held.reportedAt >= report.reportedAt { return false }
    let entry = Entry(reportedAt: report.reportedAt, capabilities: report.capabilities)
    guard let data = try? JSONEncoder().encode(entry) else { return false }
    defaults.set(data, forKey: Self.key)
    return true
  }

  private var stored: Entry? {
    guard let data = defaults.data(forKey: Self.key) else { return nil }
    return try? JSONDecoder().decode(Entry.self, from: data)
  }
}
