import Foundation
import Testing

@testable import Whirr

/// The stored resume window for the sleep timer. Five minutes until the listener picks a window,
/// Off once they choose Off, and read back in seconds.
@Suite("Sleep timer resume grace preference")
struct SleepTimerResumeGracePreferenceTests {

  private func isolatedDefaults() throws -> UserDefaults {
    let name = "SleepTimerResumeGracePreferenceTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defaults.removePersistentDomain(forName: name)
    return defaults
  }

  @Test("five minutes until a window is chosen")
  func fiveMinutesByDefault() throws {
    let preferences = UserDefaultsPlaybackPreferences(defaults: try isolatedDefaults())
    #expect(preferences.loadSleepTimerResumeGraceSeconds() == 300)
    #expect(UserDefaultsPlaybackPreferences.sleepTimerResumeGraceDefault == 300)
  }

  @Test("choosing Off is kept, not read as never chosen")
  func chosenOffStaysOff() throws {
    let defaults = try isolatedDefaults()
    defaults.set(0, forKey: UserDefaultsPlaybackPreferences.sleepTimerResumeGraceKey)
    let preferences = UserDefaultsPlaybackPreferences(defaults: defaults)
    #expect(preferences.loadSleepTimerResumeGraceSeconds() == 0)
  }

  @Test("a chosen window reads back in seconds")
  func chosenWindowReadsBack() throws {
    let defaults = try isolatedDefaults()
    defaults.set(300, forKey: UserDefaultsPlaybackPreferences.sleepTimerResumeGraceKey)
    let preferences = UserDefaultsPlaybackPreferences(defaults: defaults)
    #expect(preferences.loadSleepTimerResumeGraceSeconds() == 300)
  }

  @Test("a negative stored value is off")
  func negativeIsOff() throws {
    let defaults = try isolatedDefaults()
    defaults.set(-60, forKey: UserDefaultsPlaybackPreferences.sleepTimerResumeGraceKey)
    let preferences = UserDefaultsPlaybackPreferences(defaults: defaults)
    #expect(preferences.loadSleepTimerResumeGraceSeconds() == 0)
  }

  @Test("Settings offers Off and the agreed windows")
  func offeredWindows() {
    #expect(UserDefaultsPlaybackPreferences.sleepTimerResumeGraceOptions == [0, 120, 300, 600, 900])
  }
}
