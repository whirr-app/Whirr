import AppModel
import Foundation

/// Every string the sleep rewind sheet shows, pure so the wording is pinned without a view.
nonisolated enum SleptThroughCopy {
  /// The banner's button that opens the sheet: it shows Look Back's text, so it wears
  /// Look Back's name and symbol.
  static let lookBack = LookBackCopy.menuTitle
  static let lookBackSymbol = LookBackCopy.menuSymbol
  static let title = "Where You Drifted Off"
  /// The suggested start's caption symbol: tapping its line plays it, as any line does.
  static let startSymbol = "play.fill"
  /// The floating way back to the suggested start, once scrolled away. It names the caption it
  /// returns to; not Look Back's "Now", since nothing plays and the book stopped far later.
  static let backToStart = "Back to Start Here"
  static let backToStartSymbol = "arrow.uturn.backward"

  /// "11:42 pm", in the locale's short time style.
  static func clock(_ date: Date, timeZone: TimeZone = .current, locale: Locale = .current)
    -> String
  {
    TranscriptTimestamp.clockText(date, timeZone: timeZone, locale: locale)
  }

  /// The divider before the paragraph holding the onset.
  static func fellAsleep(onset: Date, timeZone: TimeZone = .current, locale: Locale = .current)
    -> String
  {
    "Fell asleep around \(clock(onset, timeZone: timeZone, locale: locale))"
  }

  /// The suggested start's caption, after its time: how far it sits before the onset, by the
  /// clock, so the gap between it and the Fell asleep divider is explained where both are seen.
  static func startHere(landing: Date?, onset: Date) -> String {
    guard let landing else { return "Start here" }
    let minutes = Int((onset.timeIntervalSince(landing) / 60).rounded())
    guard minutes >= 1 else { return "Start here, just before you fell asleep" }
    return "Start here, \(minutes) min before you fell asleep"
  }
}

/// What the sleep rewind sheet decides without a view.
nonisolated enum SleptThroughPresentation {
  /// The banner offers Look Back only for a downloaded book: Look Back reads local files
  ///. `isDownloaded` answers for a restored book before it loads.
  static func offersLookBack(isDownloaded: Bool) -> Bool { isDownloaded }

  /// Transcribing starts when the banner appears only for a book already loaded and downloaded;
  /// a restored book waits for the tap, since loading it ends a Smart List run.
  static func prefetches(isDownloaded: Bool, isLoaded: Bool) -> Bool { isDownloaded && isLoaded }
}
