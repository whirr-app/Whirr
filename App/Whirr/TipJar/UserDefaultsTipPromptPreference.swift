import AppModel
import Foundation

/// The tip prompt's answers. The three facts sync through `ICloudSettingsSync.syncedKeys`, so one
/// answer covers every device. Each is written only as `true`: the sync lets an iCloud value win at
/// launch, and a key never written `false` cannot be lowered by it.
///
/// `firstSeenKey` stays on the device, out of the synced keys, and is written once, from Home,
/// where protected data is known to be available.
final class UserDefaultsTipPromptPreference: TipPromptMarking {
  static let firstAnsweredKey = "tipPrompt.firstAnswered"
  static let secondAnsweredKey = "tipPrompt.secondAnswered"
  static let finishedKey = "tipPrompt.finished"
  static let firstSeenKey = "tipPrompt.firstSeen"

  static let syncedKeys = [firstAnsweredKey, secondAnsweredKey, finishedKey]

  private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  var firstAnswered: Bool { defaults.bool(forKey: Self.firstAnsweredKey) }
  var secondAnswered: Bool { defaults.bool(forKey: Self.secondAnsweredKey) }
  var finished: Bool { defaults.bool(forKey: Self.finishedKey) }

  func markFirstAnswered() { defaults.set(true, forKey: Self.firstAnsweredKey) }
  func markSecondAnswered() { defaults.set(true, forKey: Self.secondAnsweredKey) }
  func markFinished() { defaults.set(true, forKey: Self.finishedKey) }

  /// The first time Home was seen with this build, recorded now if absent.
  func firstSeen(recordingIfAbsent now: Date) -> Date {
    if let date = defaults.object(forKey: Self.firstSeenKey) as? Date { return date }
    defaults.set(now, forKey: Self.firstSeenKey)
    return now
  }
}
