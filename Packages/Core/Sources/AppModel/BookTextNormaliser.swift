import Foundation

/// Folds book text and recognised speech to one vocabulary, so the matcher compares like with
/// like: case, diacritics and punctuation go, apostrophes join, hyphens and dashes split, numbers
/// become words, and a small table folds the spellings a recogniser and a typesetter disagree on.
/// The table is not meant to be complete; the matcher tolerates what it misses.
enum BookTextNormaliser {
  /// The words of `text`, normalised.
  static func words(_ text: String) -> [String] {
    tokens(text).flatMap(expand)
  }

  /// The words of `text`, each tagged with the index of the raw token it came from, so a word a
  /// number expanded into still points back at the transcript word that said it.
  static func words(of raw: [String]) -> [(word: String, source: Int)] {
    raw.enumerated().flatMap { index, text in words(text).map { (word: $0, source: index) } }
  }

  /// Folded variants. A value of more than one word expands in place.
  static let variants: [String: [String]] = [
    "colour": ["color"], "colours": ["colors"], "coloured": ["colored"], "honour": ["honor"],
    "favour": ["favor"], "favourite": ["favorite"], "grey": ["gray"], "labour": ["labor"],
    "neighbour": ["neighbor"], "neighbours": ["neighbors"], "centre": ["center"],
    "metre": ["meter"], "metres": ["meters"], "theatre": ["theater"], "realise": ["realize"],
    "realised": ["realized"], "recognise": ["recognize"], "recognised": ["recognized"],
    "towards": ["toward"], "armour": ["armor"], "harbour": ["harbor"], "rumour": ["rumor"],
    "gonna": ["going", "to"], "wanna": ["want", "to"], "gotta": ["got", "to"],
    "mr": ["mister"], "mrs": ["missus"], "dr": ["doctor"], "st": ["saint"],
    "ok": ["okay"], "alright": ["all", "right"],
  ]

  private static let ones = [
    "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
    "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen",
    "nineteen",
  ]
  private static let tens = [
    "", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety",
  ]
  private static let irregularOrdinals = [
    "one": "first", "two": "second", "three": "third", "five": "fifth", "eight": "eighth",
    "nine": "ninth", "twelve": "twelfth",
  ]

  /// Lower-cased runs of letters and digits, after folding diacritics, joining apostrophes and
  /// dropping thousands separators.
  private static func tokens(_ text: String) -> [String] {
    let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
      .lowercased()
    var tokens: [String] = []
    var current = ""
    var previous: Character?
    let characters = Array(folded)
    for (index, character) in characters.enumerated() {
      if character == "'" || character == "\u{2019}" || character == "\u{2018}" {
        previous = character
        continue
      }
      // 1,000 is one number; a comma anywhere else ends the token.
      if character == ",", previous?.isASCIIDigit == true,
        index + 1 < characters.count, characters[index + 1].isASCIIDigit
      {
        previous = character
        continue
      }
      if character.isASCIIDigit || character.isLetter {
        current.append(character)
      } else if current.isEmpty == false {
        tokens.append(current)
        current = ""
      }
      previous = character
    }
    if current.isEmpty == false { tokens.append(current) }
    return tokens
  }

  private static func expand(_ token: String) -> [String] {
    let digits = token.prefix(while: \.isASCIIDigit)
    if digits.isEmpty {
      let letters = token.prefix(while: { $0.isASCIIDigit == false })
      if letters.count < token.count {
        // "b12": letters then a number.
        return expand(String(letters)) + expand(String(token.dropFirst(letters.count)))
      }
      return variants[token] ?? [token]
    }
    let rest = token.dropFirst(digits.count)
    guard let number = Int(digits) else { return [token] }
    if ["st", "nd", "rd", "th"].contains(rest) { return ordinal(number) }
    if rest.isEmpty { return cardinal(number) }
    return cardinal(number) + expand(String(rest))
  }

  static func cardinal(_ number: Int) -> [String] {
    switch number {
    case ..<0: return [String(number)]
    case ..<20: return [ones[number]]
    case ..<100: return [tens[number / 10]] + (number % 10 == 0 ? [] : [ones[number % 10]])
    case ..<1_000:
      return [ones[number / 100], "hundred"] + (number % 100 == 0 ? [] : cardinal(number % 100))
    case ..<1_000_000:
      return cardinal(number / 1_000) + ["thousand"]
        + (number % 1_000 == 0 ? [] : cardinal(number % 1_000))
    default: return [String(number)]
    }
  }

  static func ordinal(_ number: Int) -> [String] {
    var words = cardinal(number)
    guard let last = words.last else { return words }
    if let irregular = irregularOrdinals[last] {
      words[words.count - 1] = irregular
    } else if last.hasSuffix("y") {
      words[words.count - 1] = String(last.dropLast()) + "ieth"
    } else {
      words[words.count - 1] = last + "th"
    }
    return words
  }
}

extension Character {
  fileprivate var isASCIIDigit: Bool { isASCII && isNumber }
}
