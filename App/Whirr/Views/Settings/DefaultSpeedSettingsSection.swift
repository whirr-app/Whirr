import AppModel
import SwiftUI

/// Settings → Playback's default speed: the player's speed chips, where tapping one sets the speed
/// every title without its own inherits. The player's chips pin one title each and never write
/// the default, so this section is the one place it is set. Editing adds, removes and resets the
/// chips, which are the same shortcuts the player offers.
struct DefaultSpeedSettingsSection: View {
  let playbackRate: PlaybackRateCoordinator

  @AppStorage("player.playbackRate.presets") private var encodedRatePresets = ""
  @Environment(\.editMode) private var editMode
  @State private var isAdding = false
  @State private var draft = ""
  @State private var confirmsReset = false

  private typealias Copy = PlaybackSettingsPresentation

  private var configuration: PlaybackRatePresetConfiguration {
    PlaybackRatePresetConfiguration.decode(encodedRatePresets)
  }

  private var isEditing: Bool { editMode?.wrappedValue.isEditing == true }

  var body: some View {
    Section {
      SettingsPresetGrid(
        chips: chips,
        offersAdd: Copy.offersAdd(
          count: configuration.rates.count,
          maximum: PlaybackRatePresetConfiguration.maximumCount, isEditing: isEditing),
        addLabel: Copy.addSpeedTitle,
        // Writes through the coordinator, the only thing allowed to touch a stored speed.
        // Titles with their own speed are untouched, so it is heard at once only when what is
        // playing inherits.
        onSelect: { playbackRate.setGlobalDefault($0) },
        onRemove: remove,
        onAdd: {
          draft = ""
          isAdding = true
        })

      if isEditing && configuration.isDefault == false {
        Button(Copy.resetSpeedsTitle, role: .destructive) { confirmsReset = true }
      }
    } header: {
      Text(Copy.speedHeader).foregroundStyle(AppChrome.promptInk)
    } footer: {
      Text(Copy.speedFooter).foregroundStyle(AppChrome.promptInk)
    }
    .alert(Copy.addSpeedTitle, isPresented: $isAdding) {
      TextField(Copy.speedFieldPrompt, text: $draft)
        .keyboardType(.decimalPad)
      Button("Cancel", role: .cancel) {}
      Button("Add") { add() }
    } message: {
      Text(Copy.addSpeedMessage)
    }
    // An alert, not a dialog: a dialog anchors to the Reset row as a popover with no Cancel.
    .alert("\(Copy.resetSpeedsTitle)?", isPresented: $confirmsReset) {
      Button("Cancel", role: .cancel) {}
      Button("Reset", role: .destructive) { setRates(PlaybackRatePresetConfiguration.defaults) }
    } message: {
      Text(PlaybackRatePresetConfiguration.resetMessage)
    }
  }

  private var chips: [SettingsPresetGrid<Double>.Chip] {
    Copy.speedChips(
      encodedPresets: encodedRatePresets, defaultRate: playbackRate.globalDefaultRate,
      isEditing: isEditing
    ).map { chip in
      let title = PlaybackRatePresetConfiguration.display(chip.rate)
      return .init(
        id: chip.rate, title: title, accessibilityLabel: PlaybackRatePresetConfiguration.spokenRate(chip.rate),
        isSelected: chip.isSelected,
        isRemovable: chip.isRemovable)
    }
  }

  /// Unparseable text adds nothing; anything numeric is rounded and kept in range.
  private func add() {
    guard let rate = PlaybackRatePresetConfiguration.presetRate(fromInput: draft) else { return }
    withAnimation { encodedRatePresets = configuration.adding(rate).encoded }
  }

  private func remove(_ rate: Double) {
    setRates(configuration.rates.filter { $0 != rate })
  }

  private func setRates(_ rates: [Double]) {
    encodedRatePresets = PlaybackRatePresetConfiguration(rates: rates).encoded
  }
}
