import Foundation
import Testing

@testable import Whirr

/// The pick-up offer's switch: on until switched off, and this phone's alone.
@Suite struct UserDefaultsPickUpOfferPreferenceTests {
  private func defaults() throws -> UserDefaults {
    let name = "pick-up-offer-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defaults.removePersistentDomain(forName: name)
    return defaults
  }

  @Test func aFreshInstallOffers() throws {
    #expect(UserDefaultsPickUpOfferPreference(defaults: try defaults()).offersPickUp)
  }

  @Test func switchingItOffStopsTheOffer() throws {
    let defaults = try defaults()
    defaults.set(false, forKey: UserDefaultsPickUpOfferPreference.key)
    #expect(UserDefaultsPickUpOfferPreference(defaults: defaults).offersPickUp == false)
  }

  @Test func theSwitchIsNotSyncedThroughICloud() {
    #expect(ICloudSettingsSync.syncedKeys.contains(UserDefaultsPickUpOfferPreference.key) == false)
  }
}
