import Foundation
import Testing

@testable import AppModel

@Suite struct PodcastsOnlyModePreferenceTests {
  private static func suiteDefaults() throws -> (defaults: UserDefaults, suite: String) {
    let suite = "PodcastsOnlyModePreferenceTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    return (defaults, suite)
  }

  @Test func absentValueDefaultsOff() throws {
    let (defaults, suite) = try Self.suiteDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    #expect(PodcastsOnlyModePreference.isEnabled(defaults: defaults) == false)
  }

  @Test func enablePersistsAndReadsBack() throws {
    let (defaults, suite) = try Self.suiteDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    PodcastsOnlyModePreference.enable(defaults: defaults)

    #expect(defaults.object(forKey: PodcastsOnlyModePreference.storageKey) as? Bool == true)
    #expect(PodcastsOnlyModePreference.isEnabled(defaults: defaults))
  }

  @Test func readsOnlyTheGivenDefaults() throws {
    let (defaults, suite) = try Self.suiteDefaults()
    let (other, otherSuite) = try Self.suiteDefaults()
    defer {
      defaults.removePersistentDomain(forName: suite)
      other.removePersistentDomain(forName: otherSuite)
    }

    PodcastsOnlyModePreference.enable(defaults: defaults)

    #expect(PodcastsOnlyModePreference.isEnabled(defaults: other) == false)
  }
}
