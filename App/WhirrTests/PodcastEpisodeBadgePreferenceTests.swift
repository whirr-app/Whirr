import Foundation
import Testing

@testable import Whirr

/// The episode-badge switch and the device baseline the count starts from.
@MainActor
@Suite("Podcast episode badge preference")
struct PodcastEpisodeBadgePreferenceTests {
  @Test("badges are on until switched off, and the choice survives a new store")
  func defaultsOnAndRoundTrips() throws {
    try withDefaults { defaults in
      let preference = PodcastEpisodeBadgePreference(defaults: defaults)
      #expect(preference.isEnabled)
      preference.setEnabled(false)
      #expect(!PodcastEpisodeBadgePreference(defaults: defaults).isEnabled)
      preference.setEnabled(true)
      #expect(PodcastEpisodeBadgePreference(defaults: defaults).isEnabled)
    }
  }

  @Test("the baseline is written once, whichever caller arrives first")
  func baselineIsIdempotent() throws {
    try withDefaults { defaults in
      let first = Date(timeIntervalSince1970: 1_800_000_000)
      let observer = PodcastEpisodeBadgePreference(defaults: defaults)
      #expect(observer.establishIfNeeded(now: first) == first)
      let scene = PodcastEpisodeBadgePreference(defaults: defaults)
      #expect(scene.establishIfNeeded(now: first.addingTimeInterval(3_600)) == first)
    }
  }

  @Test("a clock moved backwards keeps the stored baseline; an unreadable one is replaced")
  func clockCorrectionAndDamage() throws {
    try withDefaults { defaults in
      let stored = Date(timeIntervalSince1970: 1_800_000_000)
      let preference = PodcastEpisodeBadgePreference(defaults: defaults)
      preference.establishIfNeeded(now: stored)
      #expect(preference.establishIfNeeded(now: stored.addingTimeInterval(-86_400)) == stored)

      defaults.set("not a date", forKey: PodcastEpisodeBadgePreference.startedAtKey)
      let now = stored.addingTimeInterval(60)
      #expect(preference.establishIfNeeded(now: now) == now)
    }
  }

  @Test("switching badges off and on keeps the original baseline")
  func toggleKeepsTheBaseline() throws {
    try withDefaults { defaults in
      let stored = Date(timeIntervalSince1970: 1_800_000_000)
      let preference = PodcastEpisodeBadgePreference(defaults: defaults)
      preference.establishIfNeeded(now: stored)
      preference.setEnabled(false)
      preference.setEnabled(true)
      #expect(preference.establishIfNeeded(now: stored.addingTimeInterval(86_400)) == stored)
    }
  }

  private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
    let suite = "PodcastEpisodeBadgePreferenceTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    try body(defaults)
  }
}
