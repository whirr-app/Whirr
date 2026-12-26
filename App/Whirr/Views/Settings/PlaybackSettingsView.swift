import AppModel
import DesignSystem
import SwiftUI

/// Settings → Playback, grouped by what each setting is for: speed, skipping, the sleep timer,
/// audio effects, then books that have both text and audio. The speed and sleep timer sections
/// draw their shortcuts as the player's chips; the toolbar's Edit button edits both.
struct PlaybackSettingsView: View {
  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif
  let playbackRate: PlaybackRateCoordinator
  /// Pick Up Offer is a book control, so podcasts-only does not draw it.
  let mode: SettingsMode

  @AppStorage(UserDefaultsPlaybackPreferences.smartRewindKey)
  private var smartRewindEnabled = true
  @AppStorage(UserDefaultsPlaybackPreferences.voiceBoostKey)
  private var voiceBoostEnabled = false
  @AppStorage(UserDefaultsPickUpOfferPreference.key) private var pickUpOfferEnabled = true
  @AppStorage(UserDefaultsTrimSilencesPreferences.enabledKey)
  private var trimSilencesEnabled = false
  @AppStorage(UserDefaultsTrimSilencesPreferences.strengthKey)
  private var trimSilencesStrength = TrimStrength.moderate
  @AppStorage(SkipIntervalConfiguration.forwardStorageKey)
  private var storedForwardSkipSeconds = SkipIntervalConfiguration.defaultForwardSeconds
  @AppStorage(SkipIntervalConfiguration.backwardStorageKey)
  private var storedBackwardSkipSeconds = SkipIntervalConfiguration.defaultBackwardSeconds

  private typealias Copy = PlaybackSettingsPresentation

  var body: some View {
    #if DEBUG
      let _ = renderProbe?.count("PlaybackSettingsView")
    #endif
    Form {
      DefaultSpeedSettingsSection(playbackRate: playbackRate)
      skipSection
      SleepTimerSettingsSection()
      audioSection
      if SettingsViewPresentation.isShown(.pickUpOffer, mode: mode) {
        pickUpOfferSection
      }
    }
    .formStyle(.grouped)
    .navigationTitle("Playback")
    .toolbar {
      ToolbarItem { EditButton() }
    }
  }

  private var skipSection: some View {
    Section {
      skipPicker(Copy.skipBackTitle, selection: skipBinding(forward: false))
      skipPicker(Copy.skipForwardTitle, selection: skipBinding(forward: true))
      Toggle(Copy.smartRewindTitle, isOn: $smartRewindEnabled)
        .tint(AppChrome.brandTint)
    } header: {
      Text(Copy.skipHeader).foregroundStyle(AppChrome.promptInk)
    } footer: {
      Text(Copy.skipFooter).foregroundStyle(AppChrome.promptInk)
    }
  }

  private func skipPicker(_ title: String, selection: Binding<Int>) -> some View {
    Picker(title, selection: selection) {
      ForEach(SkipIntervalConfiguration.presets, id: \.self) { seconds in
        Text(SkipIntervalConfiguration.displayName(seconds: seconds)).tag(seconds)
      }
    }
    .pickerStyle(.menu)
  }

  /// The app-wide defaults; a show can have its own of either.
  private var audioSection: some View {
    Section {
      Toggle(VoiceBoostCopy.toggleTitle, isOn: $voiceBoostEnabled)
        .tint(AppChrome.brandTint)
      Picker(TrimSilencesCopy.title, selection: trimChoiceBinding) {
        Text(Copy.trimSilencesOffTitle).tag(TrimStrength?.none)
        ForEach(TrimStrength.allCases, id: \.self) { strength in
          Text(TrimSilencesCopy.strengthLabel(strength)).tag(TrimStrength?.some(strength))
        }
      }
      .pickerStyle(.menu)
      .accessibilityIdentifier(TrimSilencesAccessibilityID.settingsPicker)
    } header: {
      Text(Copy.audioHeader).foregroundStyle(AppChrome.promptInk)
    } footer: {
      Text(Copy.audioFooter).foregroundStyle(AppChrome.promptInk)
    }
  }

  /// The pick-up offer's switch; this device only.
  private var pickUpOfferSection: some View {
    Section {
      Toggle(ReaderCopy.pickUpOfferSetting, isOn: $pickUpOfferEnabled)
        .tint(AppChrome.brandTint)
    } header: {
      Text(ReaderCopy.pickUpOfferSettingHeader).foregroundStyle(AppChrome.promptInk)
    } footer: {
      Text(ReaderCopy.pickUpOfferSettingFooter).foregroundStyle(AppChrome.promptInk)
    }
  }

  private func skipBinding(forward: Bool) -> Binding<Int> {
    Binding(
      get: {
        SkipIntervalConfiguration.resolvedSeconds(
          forward ? storedForwardSkipSeconds : storedBackwardSkipSeconds, forward: forward)
      },
      set: { seconds in
        if forward { storedForwardSkipSeconds = seconds } else { storedBackwardSkipSeconds = seconds }
      }
    )
  }

  /// Off keeps the stored strength, which is what turning Trim Silences on from the player's
  /// speed card, or ticking it for a show, uses.
  private var trimChoiceBinding: Binding<TrimStrength?> {
    Binding(
      get: {
        Copy.trimChoice(isEnabled: trimSilencesEnabled, strength: trimSilencesStrength)
      },
      set: { choice in
        if let choice { trimSilencesStrength = choice }
        trimSilencesEnabled = choice != nil
      }
    )
  }
}
