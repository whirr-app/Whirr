import AppModel
import Foundation

/// Settings → Playback's copy and the rules its chip grids follow. Pure, so the wording and the
/// grids' contents are pinned without a view. The page names no device: the same app runs on iPad.
nonisolated enum PlaybackSettingsPresentation {

  // MARK: - Default speed

  struct SpeedChip: Equatable, Identifiable, Sendable {
    let rate: Double
    let isSelected: Bool
    let isRemovable: Bool

    var id: Double { rate }
  }

  static let speedHeader = "Default Speed"
  static let speedFooter =
    "Titles without their own speed play at the selected speed. The player offers the same "
    + "speeds. A Focus filter can override the default."
  static let addSpeedTitle = "Add Speed"
  static let speedFieldPrompt = "Speed"
  static let resetSpeedsTitle = "Reset Speeds"

  static var addSpeedMessage: String {
    let range = PlaybackRatePresetConfiguration.allowedRange
    return
      "Enter a speed from \(PlaybackRatePresetConfiguration.display(range.lowerBound)) to \(PlaybackRatePresetConfiguration.display(range.upperBound))."
  }

  /// Outside editing, exactly the player speed card's grid with the default as the selected
  /// speed, so a default stored off the shortcuts still shows selected. Editing shows only the
  /// shortcuts, since only they can be removed, and keeps the last one.
  static func speedChips(encodedPresets: String, defaultRate: Double, isEditing: Bool)
    -> [SpeedChip]
  {
    guard isEditing else {
      return PlaybackRateMenuPresentation.options(
        encodedPresets: encodedPresets, currentRate: defaultRate
      ).map { SpeedChip(rate: $0.rate, isSelected: $0.isSelected, isRemovable: false) }
    }
    let rates = PlaybackRatePresetConfiguration.decode(encodedPresets).rates
    return rates.map { rate in
      SpeedChip(
        rate: rate, isSelected: abs(rate - defaultRate) < 0.001, isRemovable: rates.count > 1)
    }
  }

  static func offersAdd(count: Int, maximum: Int, isEditing: Bool) -> Bool {
    isEditing && count < maximum
  }

  // MARK: - Skip

  static let skipHeader = "Skip"
  static let skipBackTitle = "Skip Back"
  static let skipForwardTitle = "Skip Forward"
  static let smartRewindTitle = "Smart Rewind"
  static let skipFooter = "Smart Rewind goes back up to 10 seconds when you resume after a break."

  // MARK: - Sleep timer

  static let sleepTimerHeader = "Sleep Timer"
  static let addTimerTitle = "Add Timer"
  static let minutesFieldPrompt = "Minutes"
  static let resetTimersTitle = "Reset Timers"
  static let restartTitle = "Restart on Resume"
  static let restartFooter =
    "Restart on Resume starts the timer again if you press play soon after it stops."

  static var addTimerMessage: String {
    let range = SleepTimerPresetConfiguration.allowedRange
    return "Enter minutes from \(range.lowerBound) to \(range.upperBound)."
  }

  static func timerChipTitle(minutes: Int) -> String { "\(minutes) min" }

  static func timerChipAccessibilityLabel(minutes: Int) -> String {
    minutes == 1 ? "1 minute" : "\(minutes) minutes"
  }

  static func restartLabel(seconds: Int) -> String {
    seconds == 0 ? "Off" : "Within \(seconds / 60) min"
  }

  /// One footer for the section: the restart sentence, then sleep rewind's where its row shows.
  static func sleepTimerFooter(showsSleepRewind: Bool, hasRecentSleep: Bool?) -> String {
    guard showsSleepRewind else { return restartFooter }
    return restartFooter + " " + SleepRewindSettingsPresentation.footer(hasRecentSleep: hasRecentSleep)
  }

  // MARK: - Audio

  static let audioHeader = VoiceBoostCopy.settingsHeader
  static let trimSilencesOffTitle = "Off"
  static let audioFooter =
    "Voice Boost makes voices clearer and evens out loud and quiet passages. Trim Silences "
    + "shortens pauses in downloaded podcast episodes. Shows can have their own settings."

  /// Trim Silences as one Off / Low / High choice over its two stored values. Off keeps the
  /// stored strength, which is what turning it on from the player's speed card restores.
  static func trimChoice(isEnabled: Bool, strength: TrimStrength) -> TrimStrength? {
    isEnabled ? strength : nil
  }
}
