import Foundation

/// An episode title with its leading episode number ("247. Why…") lifted out, so a display can
/// spend the title's lines on words and show the number beside the date instead.
///
/// The prefix is an optional marker (`#`, `Ep`, `Ep.`, `Episode`, any case), one to four ASCII
/// digits, then a separator (`.`, `:`, `-`, `–`, `—`, `|`) and whitespace; a `.` may instead run
/// straight into a letter ("338.Title"). With a marker the
/// separator is optional. Without one the separator is required, which keeps "10 Things…" and
/// "1.5 Million…" whole. A bare 1900–2099 is a year ("2024: The Year in Review"), not an episode.
///
/// A positive stored number (the feed's `itunes:episode`) decides: a prefix that differs is part of
/// the title, and one that matches is stripped even when it looks like a year. A stored number never
/// adds a number the title did not show, so every surface moves the same text whether or not its
/// query loads the stored number.
///
/// Display only. Search, sorting and stored rows keep the raw title.
public struct NumberedEpisodeTitle: Sendable, Equatable {
  /// The title to draw: the raw title, or what follows a stripped prefix.
  public let title: String
  /// The number stripped from the title; nil when nothing was stripped.
  public let number: Int?

  public init(title: String, number: Int?) {
    self.title = title
    self.number = number
  }

  public init(_ rawTitle: String, storedNumber: Int? = nil) {
    let stored = storedNumber.flatMap { $0 > 0 ? $0 : nil }
    if let prefix = Prefix(rawTitle), prefix.isEpisodeNumber(stored: stored) {
      self.init(title: prefix.remainder, number: prefix.number)
    } else {
      self.init(title: rawTitle, number: nil)
    }
  }

  /// ABS stores `episodeNumber` as text.
  public init(_ rawTitle: String, storedNumberText: String?) {
    let stored = storedNumberText.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    self.init(rawTitle, storedNumber: stored)
  }
}

extension NumberedEpisodeTitle {
  struct Prefix: Equatable {
    let number: Int
    let digitCount: Int
    let hasMarker: Bool
    let remainder: String

    private static let separators: Set<Character> = [".", ":", "-", "–", "—", "|"]
    private static let markers = ["episode", "ep.", "ep"]

    init?(_ raw: String) {
      var rest = Substring(raw).drop(while: \.isWhitespace)
      let afterMarker = Self.dropMarker(rest)
      hasMarker = afterMarker != nil
      rest = (afterMarker ?? rest).drop(while: \.isWhitespace)

      let digits = rest.prefix(while: { $0.isASCII && $0.isNumber })
      guard (1...4).contains(digits.count), let number = Int(digits), number > 0 else { return nil }
      rest = rest.dropFirst(digits.count)

      let spaced = rest.drop(while: { $0 == " " })
      let hasSeparator = spaced.first.map(Self.separators.contains) ?? false
      if hasSeparator { rest = spaced.dropFirst() }
      // A full stop straight after the digits may run into a word ("338.Chairman"); a digit after
      // it is a decimal ("1.5 Million"), and other separators still need their space ("1-Up").
      let isTightFullStop = spaced.first == "." && rest.first?.isLetter == true
      guard hasSeparator || hasMarker, rest.first?.isWhitespace == true || isTightFullStop
      else { return nil }

      let remainder = rest.trimmingCharacters(in: .whitespaces)
      guard !remainder.isEmpty else { return nil }
      self.number = number
      self.digitCount = digits.count
      self.remainder = remainder
    }

    func isEpisodeNumber(stored: Int?) -> Bool {
      if let stored { return stored == number }
      let looksLikeYear = !hasMarker && digitCount == 4 && (1900...2099).contains(number)
      return !looksLikeYear
    }

    /// The text after a marker, or nil when `text` does not open with one. A marker word must be
    /// followed by a space or a digit, so "Epic 5:" is not "Ep" plus "ic".
    private static func dropMarker(_ text: Substring) -> Substring? {
      if text.first == "#" { return text.dropFirst() }
      let lowered = text.prefix(8).lowercased()
      for marker in markers where lowered.hasPrefix(marker) {
        let rest = text.dropFirst(marker.count)
        if let next = rest.first, next.isWhitespace || (next.isASCII && next.isNumber) {
          return rest
        }
      }
      return nil
    }
  }
}
