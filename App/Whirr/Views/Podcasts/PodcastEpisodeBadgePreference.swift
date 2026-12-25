import Foundation
import Observation

/// Whether show covers carry a count of recent unplayed releases, and the device instant counting
/// starts from. One instance serves every mode and screen, so a toggle in one Arrange menu reaches
/// the others without a second cached copy. Both keys stay on this device, out of
/// `ICloudSettingsSync.syncedKeys`: the baseline is this device's first foreground session.
@MainActor
@Observable
final class PodcastEpisodeBadgePreference {
  static let shared = PodcastEpisodeBadgePreference()

  static let enabledKey = "podcasts.episodeBadges.enabled"
  static let startedAtKey = "podcasts.episodeBadges.startedAt"
  static let menuTitle = "Show Episode Badges"
  static let menuSubtitle = "Unplayed releases from the last 30 days"

  @ObservationIgnored private let defaults: UserDefaults
  /// Missing means on.
  private(set) var isEnabled: Bool

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
  }

  func setEnabled(_ value: Bool) {
    guard value != isEnabled else { return }
    isEnabled = value
    defaults.set(value, forKey: Self.enabledKey)
  }

  /// The badge baseline, written once. Called from the scene-active path and again by the badge
  /// observer before its first read, so their order never matters. Never call it from service
  /// composition, background refresh or an App Intent: none of those is a foreground session.
  /// A stored date is kept even if the clock has since moved behind it; only a missing or
  /// unreadable value is replaced.
  @discardableResult
  func establishIfNeeded(now: Date) -> Date {
    if let date = defaults.object(forKey: Self.startedAtKey) as? Date { return date }
    defaults.set(now, forKey: Self.startedAtKey)
    return now
  }
}
