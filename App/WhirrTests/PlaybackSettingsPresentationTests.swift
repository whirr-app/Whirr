import AppModel
import Foundation
import Testing

@testable import Whirr

@Suite("Settings → Playback presentation")
struct PlaybackSettingsPresentationTests {

  // MARK: - Default speed chips

  @Test("outside editing the chips are the player's speeds, with the default selected")
  func speedChipsMirrorThePlayerGrid() {
    let presets = PlaybackRatePresetConfiguration(rates: [1, 1.25, 1.5]).encoded
    let chips = PlaybackSettingsPresentation.speedChips(
      encodedPresets: presets, defaultRate: 1.25, isEditing: false)

    #expect(chips.map(\.rate) == [1, 1.25, 1.5])
    #expect(chips.map(\.isSelected) == [false, true, false])
  }

  /// A default stored outside the shortcuts (1.35×, or one whose shortcut was removed) still
  /// shows as the selected chip, as the player's grid shows an off-preset speed.
  @Test("a default outside the shortcuts is shown selected after them")
  func offPresetDefaultIsShown() {
    let presets = PlaybackRatePresetConfiguration(rates: [1, 1.25, 1.5]).encoded
    let chips = PlaybackSettingsPresentation.speedChips(
      encodedPresets: presets, defaultRate: 1.35, isEditing: false)

    #expect(chips.map(\.rate) == [1, 1.25, 1.5, 1.35])
    #expect(chips.last?.isSelected == true)
  }

  @Test("editing shows only the shortcuts, each removable while more than one is left")
  func editingShowsOnlyTheShortcuts() {
    let presets = PlaybackRatePresetConfiguration(rates: [1, 1.25, 1.5]).encoded
    let chips = PlaybackSettingsPresentation.speedChips(
      encodedPresets: presets, defaultRate: 1.35, isEditing: true)
    #expect(chips.map(\.rate) == [1, 1.25, 1.5])
    #expect(chips.allSatisfy { $0.isRemovable })

    let lone = PlaybackSettingsPresentation.speedChips(
      encodedPresets: PlaybackRatePresetConfiguration(rates: [1]).encoded, defaultRate: 1,
      isEditing: true)
    #expect(lone.map(\.isRemovable) == [false])
  }

  @Test("the add chip appears only while editing and below the limit")
  func addChipNeedsEditingAndRoom() {
    #expect(PlaybackSettingsPresentation.offersAdd(count: 6, maximum: 8, isEditing: true))
    #expect(PlaybackSettingsPresentation.offersAdd(count: 6, maximum: 8, isEditing: false) == false)
    #expect(PlaybackSettingsPresentation.offersAdd(count: 8, maximum: 8, isEditing: true) == false)
  }

  @Test("the add-speed alert names the range a shortcut may take")
  func addSpeedMessageNamesTheRange() {
    #expect(PlaybackSettingsPresentation.addSpeedMessage == "Enter a speed from 0.5× to 3×.")
  }

  // MARK: - Sleep timer

  @Test("timer chips are short, and read in full to VoiceOver")
  func timerChipTitles() {
    #expect(PlaybackSettingsPresentation.timerChipTitle(minutes: 15) == "15 min")
    #expect(PlaybackSettingsPresentation.timerChipAccessibilityLabel(minutes: 1) == "1 minute")
    #expect(PlaybackSettingsPresentation.timerChipAccessibilityLabel(minutes: 45) == "45 minutes")
  }

  @Test("the restart choices read as a window")
  func restartLabels() {
    #expect(PlaybackSettingsPresentation.restartLabel(seconds: 0) == "Off")
    #expect(PlaybackSettingsPresentation.restartLabel(seconds: 300) == "Within 5 min")
  }

  @Test("the sleep timer footer adds sleep rewind's line only where that setting is shown")
  func sleepTimerFooterFollowsSleepRewind() {
    let restart = PlaybackSettingsPresentation.restartFooter
    #expect(
      PlaybackSettingsPresentation.sleepTimerFooter(showsSleepRewind: false, hasRecentSleep: nil)
        == restart)
    #expect(
      PlaybackSettingsPresentation.sleepTimerFooter(showsSleepRewind: true, hasRecentSleep: nil)
        == restart + " " + SleepRewindSettingsPresentation.footer(hasRecentSleep: nil))
  }

  // MARK: - Audio

  @Test("Trim Silences is one choice: off, or a strength")
  func trimSilencesChoice() {
    #expect(
      PlaybackSettingsPresentation.trimChoice(isEnabled: false, strength: .maximum) == nil)
    #expect(
      PlaybackSettingsPresentation.trimChoice(isEnabled: true, strength: .maximum) == .maximum)
  }

  // MARK: - Copy

  @Test("the speed footer says what the default is for and that a Focus can override it")
  func speedFooterMentionsFocus() {
    #expect(PlaybackSettingsPresentation.speedFooter.contains("without their own speed"))
    #expect(PlaybackSettingsPresentation.speedFooter.contains("Focus"))
  }

  /// The same app runs on iPad, so the page names no particular device.
  @Test("the page's copy names no particular device")
  func copyNamesNoDevice() {
    let copy = [
      PlaybackSettingsPresentation.speedFooter,
      PlaybackSettingsPresentation.skipFooter,
      PlaybackSettingsPresentation.audioFooter,
      PlaybackSettingsPresentation.sleepTimerFooter(showsSleepRewind: true, hasRecentSleep: false),
      ReaderCopy.pickUpOfferSettingFooter,
    ]
    for text in copy {
      for device in ["iPhone", "iPad", "phone"] {
        #expect(text.localizedCaseInsensitiveContains(device) == false, "\(text)")
      }
    }
  }
}
