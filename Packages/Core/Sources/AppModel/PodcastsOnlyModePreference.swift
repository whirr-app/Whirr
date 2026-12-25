import Foundation

/// Durable device-local flag for the podcasts-only launch mode.
///
/// The flag is set only by the setup screen's podcasts-only control and is never cleared by
/// signing in or logging out, so a listener who later connects a server returns to the mode after
/// a logout. It is read once per launch composition and is not part of iCloud settings sync.
///
/// The stored value is read through `object(forKey:)` rather than `bool(forKey:)` so an absent key
/// is distinguishable from one deliberately written `false`.
public enum PodcastsOnlyModePreference {
  public static let storageKey = "podcasts.onlyMode.enabled"

  /// The value in force now; an absent key reads as off.
  public static func isEnabled(defaults: UserDefaults) -> Bool {
    defaults.object(forKey: storageKey) as? Bool ?? false
  }

  /// Writes the flag on, synchronously: the setup screen's entry into the mode writes it and then
  /// rebuilds the graph, so nothing may be awaited in between.
  public static func enable(defaults: UserDefaults) {
    defaults.set(true, forKey: storageKey)
  }
}
