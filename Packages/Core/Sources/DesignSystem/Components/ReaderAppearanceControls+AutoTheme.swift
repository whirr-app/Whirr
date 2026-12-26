import SwiftUI

extension ReaderAppearanceControls {
  public var isAutoThemeOn: Bool { autoTheme?.isOn.wrappedValue == true }

  /// Auto's daytime page; `nil` without an Auto control.
  public var autoDayThemeSelection: Binding<ReaderTheme>? { autoTheme?.dayTheme }

  public var selectedAutoDayThemeTitle: String {
    guard let autoTheme else { return "" }
    let day = autoTheme.dayTheme.wrappedValue
    return autoTheme.dayThemeOptions.first { $0.theme == day }?.title ?? ""
  }

  /// The customise page leads with the daytime page while Auto is on. It reuses the theme section
  /// ID: the essentials page draws the swatches inside its own section, so the ID was free.
  var autoThemeSections: [ReaderAppearanceSection] {
    guard let autoTheme, isAutoThemeOn else { return [] }
    return [
      ReaderAppearanceSection(
        id: .theme, header: nil, footer: autoTheme.footer, rows: [.autoDayTheme])
    ]
  }
}
