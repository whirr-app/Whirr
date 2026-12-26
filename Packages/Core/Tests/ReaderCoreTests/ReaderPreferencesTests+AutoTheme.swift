import Foundation
import Testing

@testable import ReaderCore

extension ReaderPreferencesTests {
  // MARK: - Auto theme

  @Test func autoDayThemeDefaultsToLight() {
    #expect(ReaderPreferences().autoDayTheme == .light)
    #expect(ReaderPreferences(fixedLayout: true).autoDayTheme == .light)
  }

  @Test func payloadWithoutAutoDayThemeDecodesToLight() throws {
    let legacyJSON = #"{"theme":"system","fontFamily":"serif","reflowable":true}"#
    let decoded = try JSONDecoder().decode(ReaderPreferences.self, from: Data(legacyJSON.utf8))
    #expect(decoded.theme == .system)
    #expect(decoded.autoDayTheme == .light)
  }

  @Test func unknownAutoDayThemeFallsBackToLight() throws {
    let json = #"{"theme":"system","autoDayTheme":"night"}"#
    let decoded = try JSONDecoder().decode(ReaderPreferences.self, from: Data(json.utf8))
    #expect(decoded.autoDayTheme == .light)
  }

  @Test func autoDayThemeRoundTrips() throws {
    for day in ReaderAutoDayTheme.allCases {
      let original = ReaderPreferences(theme: .system, autoDayTheme: day)
      let decoded = try JSONDecoder().decode(
        ReaderPreferences.self, from: JSONEncoder().encode(original))
      #expect(decoded == original)
      #expect(decoded.autoDayTheme == day)
    }
  }

  @Test func autoResolvesToTheDaytimePageWhenLightAndDarkWhenDark() {
    #expect(ReaderPreferences(theme: .system).resolvedTheme(appIsDark: false) == .light)
    #expect(
      ReaderPreferences(theme: .system, autoDayTheme: .sepia).resolvedTheme(appIsDark: false)
        == .sepia)
    #expect(ReaderPreferences(theme: .system).resolvedTheme(appIsDark: true) == .dark)
    #expect(
      ReaderPreferences(theme: .system, autoDayTheme: .sepia).resolvedTheme(appIsDark: true)
        == .dark)
  }

  @Test func fixedThemesIgnoreTheAppAndTheDaytimePage() {
    for appIsDark in [false, true] {
      for theme in [ReaderTheme.light, .sepia, .dark] {
        let preferences = ReaderPreferences(theme: theme, autoDayTheme: .sepia)
        #expect(preferences.resolvedTheme(appIsDark: appIsDark) == theme)
      }
    }
  }

  @Test func resettingTypographyKeepsTheAutoDaytimePage() {
    let preferences = ReaderPreferences(theme: .system, autoDayTheme: .sepia, fontSizeStep: 4)
    let reset = preferences.resettingTypography()
    #expect(reset.theme == .system)
    #expect(reset.autoDayTheme == .sepia)
    #expect(reset.fontSizeStep == ReaderPreferences.defaultFontSizeStep)
  }
}
