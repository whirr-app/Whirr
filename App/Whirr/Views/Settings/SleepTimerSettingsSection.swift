import AppModel
import DesignSystem
import SwiftUI

/// Settings → Playback's sleep timer: the timers the player offers, as chips that editing adds to
/// and removes from, the restart window, and sleep rewind where the device can hold sleep data.
///
/// Turning sleep rewind on asks for Health access; the toggle stays on whatever the answer, since
/// a denial cannot be detected, and the footer says where to change it once no sleep is found.
struct SleepTimerSettingsSection: View {
  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif
  @AppStorage("player.sleepTimer.presets") private var encodedTimerPresets = ""
  @AppStorage(UserDefaultsPlaybackPreferences.sleepTimerResumeGraceKey)
  private var resumeGraceSeconds = UserDefaultsPlaybackPreferences.sleepTimerResumeGraceDefault
  @Environment(\.editMode) private var editMode
  @Environment(SleepRewindOfferModel.self) private var sleepRewind: SleepRewindOfferModel?
  @State private var isAdding = false
  @State private var draft = ""
  @State private var confirmsReset = false
  /// Whether Health held any sleep for the last week, asked on appearance and after access is
  /// requested. Only this answer is kept, for this screen (SECURITY.md rule 22).
  @State private var hasRecentSleep: Bool?

  private typealias Copy = PlaybackSettingsPresentation

  private var configuration: SleepTimerPresetConfiguration {
    SleepTimerPresetConfiguration.decode(encodedTimerPresets)
  }

  private var isEditing: Bool { editMode?.wrappedValue.isEditing == true }

  private var showsSleepRewind: Bool {
    sleepRewind.map {
      SleepRewindSettingsPresentation.showsSetting(isHealthDataAvailable: $0.isHealthDataAvailable)
    } ?? false
  }

  var body: some View {
    #if DEBUG
      let _ = renderProbe?.count("SleepTimerSettingsSection")
    #endif
    Section {
      SettingsPresetGrid(
        chips: chips,
        offersAdd: Copy.offersAdd(
          count: configuration.minutes.count,
          maximum: SleepTimerPresetConfiguration.maximumCount, isEditing: isEditing),
        addLabel: Copy.addTimerTitle,
        onRemove: remove,
        onAdd: {
          draft = ""
          isAdding = true
        })

      if isEditing && configuration.isDefault == false {
        Button(Copy.resetTimersTitle, role: .destructive) { confirmsReset = true }
      }

      Picker(Copy.restartTitle, selection: $resumeGraceSeconds) {
        ForEach(UserDefaultsPlaybackPreferences.sleepTimerResumeGraceOptions, id: \.self) {
          seconds in
          Text(Copy.restartLabel(seconds: seconds)).tag(seconds)
        }
      }
      .pickerStyle(.menu)

      if let sleepRewind, showsSleepRewind {
        sleepRewindToggle(sleepRewind)
      }
    } header: {
      Text(Copy.sleepTimerHeader).foregroundStyle(AppChrome.promptInk)
    } footer: {
      Text(Copy.sleepTimerFooter(showsSleepRewind: showsSleepRewind, hasRecentSleep: hasRecentSleep)).foregroundStyle(
        AppChrome.promptInk)
    }
    .task { await askForRecentSleep() }
    .alert(Copy.addTimerTitle, isPresented: $isAdding) {
      TextField(Copy.minutesFieldPrompt, text: $draft)
        .keyboardType(.numberPad)
      Button("Cancel", role: .cancel) {}
      Button("Add") { add() }
    } message: {
      Text(Copy.addTimerMessage)
    }
    // An alert, not a dialog: a dialog anchors to the Reset row as a popover with no Cancel.
    .alert("\(Copy.resetTimersTitle)?", isPresented: $confirmsReset) {
      Button("Cancel", role: .cancel) {}
      Button("Reset", role: .destructive) { setMinutes(SleepTimerPresetConfiguration.defaults) }
    } message: {
      Text(SleepTimerPresetConfiguration.resetMessage)
    }
  }

  private var chips: [SettingsPresetGrid<Int>.Chip] {
    let minutes = configuration.minutes
    return minutes.map { value in
      .init(
        id: value, title: Copy.timerChipTitle(minutes: value),
        accessibilityLabel: Copy.timerChipAccessibilityLabel(minutes: value),
        isRemovable: minutes.count > 1)
    }
  }

  private func sleepRewindToggle(_ model: SleepRewindOfferModel) -> some View {
    Toggle(
      SleepRewindCopy.settingTitle,
      isOn: Binding(
        get: { model.isEnabled },
        set: { enabled in Task { await setSleepRewind(enabled, model: model) } })
    )
    .tint(AppChrome.brandTint)
  }

  /// Turning it on retires the Set Up tip and asks again once the Health sheet is answered; a read
  /// before then would find nothing.
  private func setSleepRewind(_ enabled: Bool, model: SleepRewindOfferModel) async {
    if enabled { SleepRewindSetUpTip.retire() }
    hasRecentSleep = nil
    await model.setEnabled(enabled)
    await askForRecentSleep()
  }

  private func askForRecentSleep() async {
    guard let sleepRewind, showsSleepRewind, sleepRewind.isEnabled else {
      hasRecentSleep = nil
      return
    }
    hasRecentSleep = await sleepRewind.hasRecentSleep()
  }

  /// Unparseable text adds nothing; any whole number is kept in range.
  private func add() {
    guard let minutes = SleepTimerPresetConfiguration.minutes(fromInput: draft) else { return }
    withAnimation { encodedTimerPresets = configuration.adding(minutes).encoded }
  }

  private func remove(_ minutes: Int) {
    setMinutes(configuration.minutes.filter { $0 != minutes })
  }

  private func setMinutes(_ minutes: [Int]) {
    encodedTimerPresets = SleepTimerPresetConfiguration(minutes: minutes).encoded
  }
}
