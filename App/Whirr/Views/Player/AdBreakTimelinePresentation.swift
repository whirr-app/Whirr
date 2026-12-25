import AppModel
import DesignSystem
import Foundation

/// The loaded episode's ad breaks as the expanded player shows them: segments on the scrubber, a
/// line in the slot under it, and a clause in the scrubber's VoiceOver value. Only breaks that
/// overlap the bar's scope count, so the line always explains a mark the listener can see; for a
/// chapterless episode that is every break.
nonisolated enum AdBreakTimelinePresentation {
  typealias Break = AdSkipBreaks.Break

  /// A centre line, and a shorter form for when it does not fit between the clocks.
  struct Line: Equatable {
    let full: String
    let short: String
  }

  /// Where the displayed time stands against the breaks, first match winning.
  enum Situation: Equatable {
    /// A scrub is in flight and the finger is in a break: letting go there plays it.
    case scrubbingInBreak
    /// Playing or paused inside a break, with the media seconds to its end.
    case inBreak(secondsLeft: Double)
  }

  /// One line for the slot under the bar. Each kind is drawn as its own branch, so a change of
  /// kind fades while a countdown within one only updates its text.
  enum Centre: Equatable {
    case precision(String)
    case adBreak(Line)
    case remaining(String)
  }

  /// What the slot says, first match winning: the precision label while a slowed scrub is in
  /// flight; the line for a break on the bar; otherwise, when a chapter narrows the scope, the
  /// time left in the whole item, which chapter scoping would hide. A chapterless item's bar
  /// already spans it, so its remainder is never shown twice.
  static func centre(
    precisionLabel: String?, situation: Situation?, isChapter: Bool, remainingLabel: String?
  ) -> Centre? {
    if let precisionLabel { return .precision(precisionLabel) }
    if let situation { return .adBreak(line(for: situation)) }
    guard isChapter, let remainingLabel else { return nil }
    return .remaining(remainingLabel)
  }

  // MARK: - Marks

  /// The breaks overlapping `[scopeStart, scopeEnd]`, each clipped to it and mapped to the bar. A
  /// break crossing the scope's edge clips to 0 or 1, where the scrubber cuts no gap.
  static func marks(
    breaks: AdSkipBreaks?, scopeStart: Double, scopeEnd: Double
  ) -> [PlaybackScrubber.Mark] {
    visibleBreaks(breaks, scopeStart: scopeStart, scopeEnd: scopeEnd).map { line in
      PlaybackScrubber.Mark(
        start: PlayerTimeFormatting.scopedFraction(
          currentTime: line.start, start: scopeStart, end: scopeEnd),
        end: PlayerTimeFormatting.scopedFraction(
          currentTime: line.end, start: scopeStart, end: scopeEnd))
    }
  }

  static func visibleBreaks(
    _ breaks: AdSkipBreaks?, scopeStart: Double, scopeEnd: Double
  ) -> [Break] {
    guard let breaks, scopeStart.isFinite, scopeEnd.isFinite, scopeEnd > scopeStart else {
      return []
    }
    return breaks.breaks.filter { $0.start < scopeEnd && scopeStart < $0.end }
  }

  // MARK: - Situation

  /// Loading at a break's start skips it. Releasing a scrub there plays it.
  static func situation(
    breaks: AdSkipBreaks?, time: Double, isScrubbing: Bool, scopeStart: Double, scopeEnd: Double
  ) -> Situation? {
    guard time.isFinite else { return nil }
    let visible = visibleBreaks(breaks, scopeStart: scopeStart, scopeEnd: scopeEnd)
    if isScrubbing, visible.contains(where: { $0.start <= time && time < $0.end }) {
      return .scrubbingInBreak
    }
    if let current = visible.first(where: { $0.start < time && time < $0.end }) {
      return .inBreak(secondsLeft: current.end - time)
    }
    return nil
  }

  // MARK: - Copy

  static func line(for situation: Situation) -> Line {
    switch situation {
    case .scrubbingInBreak:
      return Line(full: "Ad break · plays if you let go here", short: "Plays if you let go")
    case .inBreak(let secondsLeft):
      let left = PlayerTimeFormatting.clock(secondsLeft.rounded(.up))
      return Line(full: "In an ad break · \(left) left", short: "Ad break · \(left) left")
    }
  }

  /// The VoiceOver clause for the scrubber's value. VoiceOver does not drag, so a scrub's
  /// situation has none.
  static func accessibilityClause(for situation: Situation) -> String? {
    switch situation {
    case .scrubbingInBreak:
      return nil
    case .inBreak(let secondsLeft):
      return "in an ad break, \(spokenDuration(secondsLeft.rounded(.up))) left"
    }
  }

  /// "1 minute 12 seconds", "56 minutes 30 seconds", "1 hour 2 minutes".
  private static func spokenDuration(_ seconds: Double) -> String {
    let parts = PlayerTimeFormatting.clockParts(seconds)
    var words: [String] = []
    if parts.hours > 0 { words.append("\(parts.hours) \(parts.hours == 1 ? "hour" : "hours")") }
    if parts.minutes > 0 {
      words.append("\(parts.minutes) \(parts.minutes == 1 ? "minute" : "minutes")")
    }
    if parts.seconds > 0 || words.isEmpty {
      words.append("\(parts.seconds) \(parts.seconds == 1 ? "second" : "seconds")")
    }
    return words.joined(separator: " ")
  }
}
