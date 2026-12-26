import SwiftUI
import Testing

@testable import DesignSystem

@MainActor
extension ReaderComponentTests {
  // MARK: - Auto theme

  /// One Auto control whose bindings write through to the caller's variables.
  func makeAutoThemeControl(
    isOn: Binding<Bool>, dayTheme: Binding<ReaderTheme> = .constant(.light)
  ) -> ReaderAutoThemeControl {
    ReaderAutoThemeControl(
      isOn: isOn,
      dayTheme: dayTheme,
      dayThemeOptions: [
        ReaderThemeOption(theme: .light, title: "Light", accessibilityLabel: "Light page"),
        ReaderThemeOption(theme: .sepia, title: "Sepia", accessibilityLabel: "Sepia page"),
      ],
      title: "Auto",
      accessibilityLabel: "Auto theme",
      dayThemeLabel: "Daytime page",
      footer: "Auto follows the app's appearance.")
  }

  @Test("an Auto control adds an Auto swatch ahead of the three fixed themes")
  func autoControlAddsAutoSwatchFirst() {
    let controls = makeAppearanceControls(
      autoTheme: makeAutoThemeControl(isOn: .constant(false)))

    #expect(
      controls.themeSwatches.map(\.id)
        == [.auto, .theme(.light), .theme(.sepia), .theme(.dark)])
    let auto = controls.themeSwatches.first { $0.id == .auto }
    #expect(auto?.title == "Auto")
    #expect(auto?.accessibilityLabel == "Auto theme")
    #expect(auto?.splitTheme == .dark)
  }

  @Test("the Auto swatch draws the daytime page beside dark")
  func autoSwatchDrawsTheDaytimePage() {
    let controls = makeAppearanceControls(
      autoTheme: makeAutoThemeControl(isOn: .constant(true), dayTheme: .constant(.sepia)))

    let auto = controls.themeSwatches.first { $0.id == .auto }
    #expect(auto?.theme == .sepia)
    #expect(auto?.splitTheme == .dark)
  }

  @Test("while Auto is on, only the Auto swatch is selected")
  func onlyAutoIsSelectedWhileOn() {
    // The page's theme is the resolved one, which matches a fixed swatch.
    let controls = makeAppearanceControls(
      theme: .constant(.dark), autoTheme: makeAutoThemeControl(isOn: .constant(true)))

    let selected = controls.themeSwatches.filter(\.isSelected).map(\.id)
    #expect(selected == [.auto])
    let dark = controls.themeSwatches.first { $0.id == .theme(.dark) }
    #expect(dark?.hasSelectedRing == false)
    #expect(dark?.accessibilityTraits.contains(.isSelected) == false)
  }

  @Test("while Auto is off, the matching fixed swatch is the only one selected")
  func fixedSwatchIsSelectedWhileAutoIsOff() {
    let controls = makeAppearanceControls(
      theme: .constant(.sepia), autoTheme: makeAutoThemeControl(isOn: .constant(false)))

    #expect(controls.themeSwatches.filter(\.isSelected).map(\.id) == [.theme(.sepia)])
  }

  @Test("tapping a fixed swatch leaves Auto, and tapping Auto returns to it")
  func tappingSwatchesMovesInAndOutOfAuto() {
    var isOn = true
    var theme = ReaderTheme.dark
    let controls = makeAppearanceControls(
      theme: Binding(get: { theme }, set: { theme = $0 }),
      autoTheme: makeAutoThemeControl(isOn: Binding(get: { isOn }, set: { isOn = $0 })))

    controls.themeSwatches.first { $0.id == .theme(.sepia) }?.select()
    #expect(isOn == false)
    #expect(theme == .sepia)

    controls.themeSwatches.first { $0.id == .auto }?.select()
    #expect(isOn == true)
  }

  @Test("the customise page leads with the daytime page only while Auto is on")
  func daytimePageRowAppearsOnlyWhileAutoIsOn() {
    let on = makeAppearanceControls(
      level: .customise, autoTheme: makeAutoThemeControl(isOn: .constant(true)))
    let off = makeAppearanceControls(
      level: .customise, autoTheme: makeAutoThemeControl(isOn: .constant(false)))

    #expect(on.sections.map(\.id) == [.theme, .text, .typography, .layout])
    #expect(on.sections.first?.rows == [.autoDayTheme])
    #expect(on.sections.first?.footer == "Auto follows the app's appearance.")
    #expect(off.sections.map(\.id) == [.text, .typography, .layout])
  }

  @Test("the essentials page is unchanged by an Auto control")
  func essentialsAreUnchangedByAutoControl() {
    let controls = makeAppearanceControls(
      autoTheme: makeAutoThemeControl(isOn: .constant(true)))

    #expect(controls.sections.map(\.id) == [.essentials])
    #expect(controls.sections.first?.rows == [.fontSize, .theme, .customise])
  }

  @Test("the daytime page choices select through the Auto control")
  func daytimePageSelectionsWriteTheDayTheme() {
    var day = ReaderTheme.light
    let controls = makeAppearanceControls(
      level: .customise,
      autoTheme: makeAutoThemeControl(
        isOn: .constant(true), dayTheme: Binding(get: { day }, set: { day = $0 })))

    #expect(controls.selectedAutoDayThemeTitle == "Light")
    controls.autoDayThemeSelection?.wrappedValue = .sepia
    #expect(day == .sepia)
  }
}
