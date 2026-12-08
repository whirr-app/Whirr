import AdSkip
import ReaderCore

@testable import AppModel

enum ReadAlongFixtures {
  /// A match whose exact pairs are `(bookWord, start)`.
  static func match(_ pairs: [(Int, Double)], exact: Bool = true) -> BookTextMatch {
    BookTextMatch(
      landing: pairs.last?.0 ?? 0, first: pairs.first?.0 ?? 0, confidence: 1,
      pairs: pairs.map { .init(bookWord: $0.0, start: $0.1, isExact: exact) })
  }

  /// A match with one word per second starting at book word `word` at time `start`.
  static func steady(from word: Int, at start: Double, count: Int) -> BookTextMatch {
    match((0..<count).map { (word + $0, start + Double($0)) })
  }

  static func span(_ start: Double, _ end: Double) -> TimeSpan {
    TimeSpan(start: start, end: end)
  }

  /// Elements of the given word counts, each word a distinct letters-only token.
  static func book(_ counts: [Int]) -> BookText {
    var next = 0
    let elements = counts.enumerated().map { index, count -> BookTextElement in
      let words = (0..<count).map { _ in
        defer { next += 1 }
        return SyntheticBook.word(next)
      }
      return BookTextElement(id: "e\(index)", text: words.joined(separator: " "), href: "c.xhtml")
    }
    return BookText(elements: elements)
  }

  static func sentence(_ id: String, _ text: String) -> BookTextSentence {
    BookTextSentence(id: id, text: text)
  }
}
