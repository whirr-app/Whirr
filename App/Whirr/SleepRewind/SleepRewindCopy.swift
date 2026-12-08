import AppModel
import Foundation
import PlayerCore

/// Every string sleep rewind shows, pure so the wording is pinned without a view.
nonisolated enum SleepRewindCopy {
  static let settingTitle = "Rewind to When I Fell Asleep"
  static let settingFooter =
    "Rewinding to when you fell asleep uses sleep that Apple Watch or another tracker saves to "
    + "Health. Sleep data stays on this device."
  /// Added to the footer when the setting is on and Health holds no sleep from the last week. A
  /// denial cannot be told apart from no tracker, so it names both.
  static let noRecentSleep = "No sleep from the last week is in Health yet, or Whirr can't read it."
  /// Follows `noRecentSleep`, the one time where to change access is worth saying.
  static let changeAccess = "To change access, open the Health app, tap your profile, then Apps."
  static let notNow = "Not Now"
  static let symbol = "bed.double"

  /// The Set Up tip, shown only while the setting can still be turned on.
  static let tipTitle = "Fell Asleep Listening?"
  static let tipMessage =
    "With Apple Watch or a sleep app, Whirr can offer to play from when you drifted off."
  static let tipSetUp = "Set Up"

  /// The banner's title: an offer, so the clock time can sit in the detail's sentence, where it
  /// reads as a time of day and not as a book position beside the player's timestamps.
  static let title = "Fell asleep listening?"

  /// "You fell asleep at 11:42 pm, in Chapter 12": the onset in the locale's short time style, and
  /// the chapter holding the target. Without a titled chapter, the onset alone.
  static func detail(
    target: SleepRewindTarget, chapters: [PlaybackChapter], timeZone: TimeZone = .current,
    locale: Locale = .current
  ) -> String {
    var style = Date.FormatStyle(date: .omitted, time: .shortened)
    style.timeZone = timeZone
    style.locale = locale
    let asleep = "You fell asleep at \(target.onset.formatted(style))"
    guard
      let title = chapters.last(where: { $0.start <= target.position })?.title?
        .trimmingCharacters(in: .whitespacesAndNewlines),
      title.isEmpty == false
    else { return asleep }
    return "\(asleep), in \(title)"
  }

  /// "Rewind 13 Minutes", "Rewind 1 Hour 20 Minutes": the banner's play, naming how far back in
  /// book time, in whole minutes. Abbreviated, "Rewind 1 hr 20 min", for a row too narrow.
  static func rewind(seconds: Double, abbreviated: Bool = false) -> String {
    let minutes = max(1, Int((seconds / 60).rounded()))
    let hours = minutes / 60
    let remainder = minutes % 60
    func unit(_ count: Int, _ name: String, _ short: String) -> String {
      abbreviated ? "\(count) \(short)" : "\(count) \(name)\(count == 1 ? "" : "s")"
    }
    let amount =
      switch (hours, remainder) {
      case (0, _): unit(minutes, "Minute", "min")
      case (_, 0): unit(hours, "Hour", "hr")
      default: "\(unit(hours, "Hour", "hr")) \(unit(remainder, "Minute", "min"))"
      }
    return "Rewind \(amount)"
  }

  /// "Rewind 13 min?": the mini player's subtitle while the offer shows. An offer, not
  /// the onset's time, and abbreviated so it survives the bar's one line beside the transport.
  static func miniSubtitle(target: SleepRewindTarget) -> String {
    "\(rewind(seconds: target.skippedBack, abbreviated: true))?"
  }
}
