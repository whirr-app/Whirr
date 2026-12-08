import AppModel
import Foundation

/// The pick-up offer's switch, read as a book opens. Device-only: it is not on
/// `ICloudSettingsSync`'s allowlist, because which format was used last is this phone's alone.
struct UserDefaultsPickUpOfferPreference: PickUpOfferPreference {
  static let key = "reader.pickUpOffer.enabled"

  // `UserDefaults` is documented thread-safe but predates `Sendable`; see
  // `UserDefaultsPlaybackPreferences`.
  private nonisolated(unsafe) let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  /// Absent means never set, which is on.
  var offersPickUp: Bool {
    guard defaults.object(forKey: Self.key) != nil else { return true }
    return defaults.bool(forKey: Self.key)
  }
}
