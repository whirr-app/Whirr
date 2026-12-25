import AppModel
import SwiftUI

/// Where the setup sheet was raised from, and what its answers write.
enum AdSkipSetupPresentation {
  enum Origin: Equatable {
    /// The player's one-time offer.
    case offer
    /// Turning Reduce Ads on in Settings while no choice is recorded.
    case settings
  }

  static let title = "Skip ads automatically"
  static let subtitle = "Whirr learns what an ad sounds like, then skips it."
  static let turnOn = "Turn On"
  static let notNow = "Not Now"
  static let done = "Done"
  static let doneTitle = "Reduce Ads is on"
  static let doneInstalled = "Ads are found as episodes download."
  static let doneWaitingForWiFi = "The speech model downloads on Wi-Fi, then ads are found."
  static let doneDownloading = "The speech model is downloading, then ads are found."
  /// Never a promise that every episode downloads: the listener's download settings still apply.
  static let downloadNewEpisodesDetail = "More episodes to learn from, within your download settings."
  static let downloadsNotTurnedOn = "Automatic downloads weren’t turned on"

  /// The animation's one VoiceOver label; its bars are decorative.
  static let animationLabel =
    "Whirr hears an ad in one episode, finds the same audio in another, and skips it."
  static let firstEpisode = "Episode 41"
  static let secondEpisode = "Episode 42"
  /// The last phase shows `receipt` in the captions' place.
  static let captions = ["Hears audio that repeats", "Learns it’s an ad"]
  /// The player's receipt, word for word (`AdSkipReceiptPresentation.text`).
  static let receipt = "Skipped 0:32 of ads"

  /// Not Now, or the sheet swiped away. From the offer it answers the offer, as the capsule's
  /// close does, so the offer does not come back; from Settings it writes nothing.
  static func notNow(from origin: Origin, store: AdSkipOfferStore) {
    if origin == .offer { store.markAnswered() }
  }

  /// Turning the Reduce Ads switch on raises the sheet only while no choice is recorded on this
  /// device or a synced one; afterwards the switch behaves as it always has.
  static func presentsFromSettings(turningOn: Bool, hasChosenSetting: Bool) -> Bool {
    turningOn && hasChosenSetting == false
  }

  /// The done state's line, from the asset after Turn On.
  static func doneDetail(_ asset: AdSkipSettingsModel.Asset) -> String {
    switch asset {
    case .waitingForWiFi: doneWaitingForWiFi
    case .downloading: doneDownloading
    case .failed: AdSkipSettingsCopy.failed
    case .installed, .checking, .unavailable, .notInstalled: doneInstalled
    }
  }
}

/// Raises the setup sheet from the view that hosts it. Equal to every other presenter: each one
/// only sets its host's flag, so a fresh closure on every host update must not invalidate the
/// offer that reads it.
struct AdSkipSetupPresenter: Equatable {
  let present: @MainActor () -> Void

  @MainActor func callAsFunction() { present() }

  static func == (_: Self, _: Self) -> Bool { true }
}

extension EnvironmentValues {
  /// Set by the expanded player, which hosts the setup sheet: the offer that asks for it is
  /// removed as soon as Turn On writes the setting, so it cannot host the sheet itself.
  @Entry var presentAdSkipSetup: AdSkipSetupPresenter? = nil
}
