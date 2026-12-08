import Foundation
import Persistence

/// The ebook's place as a fraction of the audio's length. `isAligned` is false when no chapter
/// matched, and the fraction is then the ebook's own.
struct AlignedEbookPlace: Equatable, Sendable {
  var fraction: Double
  var isAligned: Bool
}

/// Maps the ebook's whole-book fraction onto the audio's timeline through chapters both formats
/// name alike. The two whole-book fractions disagree by the share each spends on front matter and
/// on each chapter, which put "A Trade of Blood" 20 minutes apart at the same sentence.
enum FormatAlignment {
  /// How far a title match may sit from its own fraction and still count: further off
  /// is a generic title ("Notes", another part's "Chapter 1") matching the wrong chapter.
  static let plausibleSpread = 0.2

  /// A point both formats agree on: an ebook progression and the audio time it is spoken at.
  struct Knot: Equatable {
    var progression: Double
    var time: Double
  }

  static func ebookPlace(
    _ progress: Double, contents: [StoredEbookTOCEntry], chapters: [StoredItemChapter],
    duration: Double
  ) -> AlignedEbookPlace {
    let clamped = min(max(progress, 0), 1)
    let matched = knots(contents: contents, chapters: chapters, duration: duration)
    guard matched.isEmpty == false else { return AlignedEbookPlace(fraction: clamped, isAligned: false) }
    let all =
      [Knot(progression: 0, time: 0)] + matched + [Knot(progression: 1, time: duration)]
    for (lower, upper) in zip(all, all.dropFirst()) where clamped <= upper.progression {
      let span = upper.progression - lower.progression
      let share = span > 0 ? (clamped - lower.progression) / span : 1
      let time = lower.time + share * (upper.time - lower.time)
      return AlignedEbookPlace(fraction: min(max(time / duration, 0), 1), isAligned: true)
    }
    return AlignedEbookPlace(fraction: 1, isAligned: true)
  }

  /// Contents entries matched, in order, to the first audio chapter from the last match onward
  /// whose title answers to theirs. A match is kept only when it moves forward on both scales and
  /// is plausible; entries sharing a resource share a progression, so only the first is kept.
  static func knots(
    contents: [StoredEbookTOCEntry], chapters: [StoredItemChapter], duration: Double
  ) -> [Knot] {
    guard duration > 0, duration.isFinite else { return [] }
    let keys = chapters.map { $0.title.map(titleKeys) ?? [] }
    var knots: [Knot] = []
    var cursor = 0
    for entry in contents {
      guard let progression = entry.startProgression else { continue }
      let title = normalised(entry.title)
      guard title.isEmpty == false,
        let index = keys[cursor...].firstIndex(where: { $0.contains(title) })
      else { continue }
      let start = chapters[index].start
      let last = knots.last ?? Knot(progression: 0, time: 0)
      guard progression > last.progression, start >= last.time,
        abs(progression - start / duration) <= plausibleSpread
      else { continue }
      knots.append(Knot(progression: progression, time: start))
      cursor = index
    }
    return knots
  }

  /// What an audio chapter answers to: its whole title, and each part of a title joined with a
  /// spaced dash ("Part I: A Most Curated Butchering - Chapter 1").
  static func titleKeys(_ title: String) -> Set<String> {
    var parts = [title]
    for separator in [" - ", " – ", " — "] {
      parts = parts.flatMap { $0.components(separatedBy: separator) }
    }
    return Set(([title] + parts).map(normalised).filter { $0.isEmpty == false })
  }

  /// Case, diacritics and punctuation folded to single spaces; a Roman numeral after a numbering
  /// word becomes its Arabic number, so "Chapter IV" matches "Chapter 4".
  static func normalised(_ title: String) -> String {
    let words =
      title
      .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
      .lowercased()
      .split { ($0.isLetter || $0.isNumber) == false }
      .map(String.init)
    var result: [String] = []
    for word in words {
      if let previous = result.last, numberingWords.contains(previous),
        let value = romanValue(word)
      {
        result.append(String(value))
      } else {
        result.append(word)
      }
    }
    return result.joined(separator: " ")
  }

  private static let numberingWords: Set<String> = ["chapter", "part", "book", "act"]

  /// The value of a canonical lowercase Roman numeral from 1 to 3999; nil for anything else.
  static func romanValue(_ word: String) -> Int? {
    let values: [Character: Int] = ["i": 1, "v": 5, "x": 10, "l": 50, "c": 100, "d": 500, "m": 1000]
    let digits = word.compactMap { values[$0] }
    guard digits.isEmpty == false, digits.count == word.count else { return nil }
    var total = 0
    for (offset, digit) in digits.enumerated() {
      let next = offset + 1 < digits.count ? digits[offset + 1] : 0
      total += next > digit ? -digit : digit
    }
    guard (1...3999).contains(total), roman(total) == word else { return nil }
    return total
  }

  private static func roman(_ value: Int) -> String {
    let table: [(Int, String)] = [
      (1000, "m"), (900, "cm"), (500, "d"), (400, "cd"), (100, "c"), (90, "xc"),
      (50, "l"), (40, "xl"), (10, "x"), (9, "ix"), (5, "v"), (4, "iv"), (1, "i"),
    ]
    var remaining = value
    var result = ""
    for (amount, letters) in table {
      while remaining >= amount {
        result += letters
        remaining -= amount
      }
    }
    return result
  }
}

extension StoredFormatRecency {
  /// The ebook's place on the audio's scale; nil without an ebook position or a known length.
  var alignedEbookPlace: AlignedEbookPlace? {
    guard let ebookProgress, let duration = durationSeconds, duration > 0, duration.isFinite
    else { return nil }
    return FormatAlignment.ebookPlace(
      ebookProgress, contents: ebookContents, chapters: audioChapters, duration: duration)
  }
}
