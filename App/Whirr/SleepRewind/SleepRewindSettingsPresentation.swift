import Foundation

/// Whether sleep rewind's setting and its invitation appear. Pure, so the rules are pinned
/// without a view. The toggle itself is a row of Settings → Playback's sleep timer section.
nonisolated enum SleepRewindSettingsPresentation {
  /// The Settings row: only where the device can hold sleep data.
  static func showsSetting(isHealthDataAvailable: Bool) -> Bool { isHealthDataAvailable }

  /// The Set Up tip: only while there is something to set up.
  static func offersSetUp(isHealthDataAvailable: Bool, isEnabled: Bool) -> Bool {
    isHealthDataAvailable && isEnabled == false
  }

  /// Sleep rewind's part of the section footer. The no-sleep line, and where to change Health
  /// access, are added only once a read found none. Nil means not asked yet, or the
  /// setting is off.
  static func footer(hasRecentSleep: Bool?) -> String {
    hasRecentSleep == false
      ? "\(SleepRewindCopy.settingFooter) \(SleepRewindCopy.noRecentSleep) \(SleepRewindCopy.changeAccess)"
      : SleepRewindCopy.settingFooter
  }
}
