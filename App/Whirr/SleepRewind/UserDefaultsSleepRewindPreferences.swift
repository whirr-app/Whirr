import AppModel
import Foundation

/// Sleep rewind's setting and pending candidate in `UserDefaults`. Not in `ICloudSettingsSync`'s
/// allowlist: Health access is granted per device, so the setting is too.
nonisolated final class UserDefaultsSleepRewindPreferences: SleepRewindPreferences,
  @unchecked Sendable
{
  static let enabledKey = "sleepRewind.enabled"
  static let candidateKey = "sleepRewind.candidate"

  private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  var isEnabled: Bool {
    get { defaults.bool(forKey: Self.enabledKey) }
    set { defaults.set(newValue, forKey: Self.enabledKey) }
  }

  var candidate: SleepRewindCandidate? {
    get {
      defaults.data(forKey: Self.candidateKey).flatMap {
        try? JSONDecoder().decode(SleepRewindCandidate.self, from: $0)
      }
    }
    set {
      guard let newValue, let data = try? JSONEncoder().encode(newValue) else {
        defaults.removeObject(forKey: Self.candidateKey)
        return
      }
      defaults.set(data, forKey: Self.candidateKey)
    }
  }
}
