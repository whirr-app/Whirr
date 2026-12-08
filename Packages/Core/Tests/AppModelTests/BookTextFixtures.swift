import AdSkip
import ReaderCore

@testable import AppModel

/// A synthetic book: seeded pseudo-random words from a made-up vocabulary, so every 4-word
/// shingle is effectively unique, cut into paragraph elements. No real text is needed, and none
/// is committed.
struct SyntheticBook {
  var words: [String]
  var paragraphLength: Int

  init(seed: UInt64, wordCount: Int, paragraphLength: Int = 60, vocabulary: Int = 3_000) {
    var generator = SeededGenerator(seed: seed)
    let lexicon = (0..<vocabulary).map { Self.word($0) }
    words = (0..<wordCount).map { _ in lexicon[Int(generator.next() % UInt64(vocabulary))] }
    self.paragraphLength = paragraphLength
  }

  /// Made-up words: letters only, so normalisation leaves them alone.
  static func word(_ index: Int) -> String {
    let letters = Array("bcdfghjklmnpqrstvwxz")
    let vowels = Array("aeiou")
    var n = index
    var result = ""
    repeat {
      result.append(letters[n % letters.count])
      n /= letters.count
      result.append(vowels[n % vowels.count])
      n /= vowels.count
    } while n > 0
    return result
  }

  var elements: [BookTextElement] {
    stride(from: 0, to: words.count, by: paragraphLength).enumerated().map { index, start in
      let end = min(words.count, start + paragraphLength)
      return BookTextElement(
        id: "e\(index)", text: words[start..<end].joined(separator: " "),
        href: "chapter\(index / 20).xhtml", progression: Double(index % 20) / 20)
    }
  }

  var text: BookText { BookText(elements: elements) }

  /// The spoken words for book words `range`, one every 0.4 s from `start`.
  func transcript(_ range: Range<Int>, start: Double = 0) -> [TranscriptWord] {
    Self.timed(Array(words[range]), start: start)
  }

  static func timed(_ words: [String], start: Double = 0) -> [TranscriptWord] {
    words.enumerated().map { index, text in
      TranscriptWord(
        text: text, start: start + Double(index) * 0.4, end: start + Double(index) * 0.4 + 0.3)
    }
  }
}

/// Recognition errors at a seeded rate: substitutions, insertions and deletions in equal parts.
/// The made-up words are letters only, so none expands as a number would.
func corrupted(_ words: [String], rate: Double, seed: UInt64) -> [String] {
  var generator = SeededGenerator(seed: seed)
  var result: [String] = []
  for word in words {
    let roll = Double(generator.next() % 10_000) / 10_000
    guard roll < rate else {
      result.append(word)
      continue
    }
    switch generator.next() % 3 {
    case 0: result.append("zzq" + SyntheticBook.word(Int(generator.next() % 1_000)))
    case 1: result += [word, "yyq" + SyntheticBook.word(Int(generator.next() % 1_000))]
    default: break
    }
  }
  return result
}

struct SeededGenerator {
  private var state: UInt64

  init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }

  mutating func next() -> UInt64 {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    var z = state
    z = (z ^ (z >> 33)) &* 0xFF51_AFD7_ED55_8CCD
    return z ^ (z >> 33)
  }
}
