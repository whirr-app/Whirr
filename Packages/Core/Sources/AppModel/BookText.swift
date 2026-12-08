import Foundation
import ReaderCore

/// The open publication's text as the matcher reads it: every element's normalised words in book
/// order, and an index of the book's 4-word shingles. Built once per reader session, held in
/// memory only (SECURITY.md rule 20).
public struct BookText: Sendable {
  public let elements: [BookTextElement]
  /// Every normalised word of the book, as vocabulary ids.
  let words: [Int32]
  /// The element each word belongs to.
  let wordElement: [Int32]
  /// The book word each element starts at; an element with no words starts where the next does.
  let elementFirstWord: [Int]
  let vocabulary: [String: Int32]
  /// Vocabulary ids back to their spelling, for the alignment's near-miss test.
  let spelling: [String]
  /// Book word offsets at which each shingle starts.
  let shingles: [Shingle: [Int32]]
  private let elementIndex: [String: Int]

  public var wordCount: Int { words.count }

  public init(elements: [BookTextElement]) {
    var vocabulary: [String: Int32] = [:]
    var words: [Int32] = []
    var wordElement: [Int32] = []
    var elementFirstWord: [Int] = []
    for (index, element) in elements.enumerated() {
      elementFirstWord.append(words.count)
      for word in BookTextNormaliser.words(element.text) {
        words.append(Self.id(of: word, in: &vocabulary))
        wordElement.append(Int32(index))
      }
    }
    var shingles: [Shingle: [Int32]] = [:]
    if words.count >= Shingle.length {
      for start in 0...(words.count - Shingle.length) {
        shingles[Shingle(words, at: start), default: []].append(Int32(start))
      }
    }
    self.elements = elements
    self.words = words
    self.wordElement = wordElement
    self.elementFirstWord = elementFirstWord
    self.vocabulary = vocabulary
    self.shingles = shingles
    var spelling = [String](repeating: "", count: vocabulary.count)
    for (word, id) in vocabulary { spelling[Int(id)] = word }
    self.spelling = spelling
    elementIndex = Dictionary(
      elements.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
  }

  /// The element holding book word `offset`, and the word's offset within it.
  public func location(ofWord offset: Int) -> BookTextLocation? {
    guard words.isEmpty == false else { return nil }
    let clamped = min(max(offset, 0), words.count - 1)
    let element = Int(wordElement[clamped])
    return BookTextLocation(
      elementID: elements[element].id, wordOffset: clamped - elementFirstWord[element])
  }

  /// The book word offset of a place in the text; nil for an element this text does not hold.
  public func wordOffset(of location: BookTextLocation) -> Int? {
    guard let index = elementIndex[location.elementID] else { return nil }
    return min(elementFirstWord[index] + max(0, location.wordOffset), max(0, words.count - 1))
  }

  /// The book word the first element of `href` starts at, for a contents entry. An href with a
  /// fragment is looked up by its resource.
  public func firstWord(ofResource href: String) -> Int? {
    let resource = href.split(separator: "#", maxSplits: 1).first.map(String.init) ?? href
    guard let index = elements.firstIndex(where: { $0.href == resource }) else { return nil }
    return elementFirstWord[index]
  }

  /// The book word nearest a reading position's place in its resource, when the renderer cannot
  /// say which element is first on screen.
  public func firstWord(ofResource href: String, progression: Double) -> Int? {
    let candidates = elements.indices.filter { elements[$0].href == href }
    guard let first = candidates.first else { return nil }
    let chosen = candidates.last { (elements[$0].progression ?? 0) <= progression } ?? first
    return elementFirstWord[chosen]
  }

  /// The first word of the element before the one holding book word `offset`, so a target from
  /// an approximate position replays a little rather than skipping.
  public func firstWord(ofElementBefore offset: Int) -> Int {
    guard words.isEmpty == false else { return 0 }
    let element = Int(wordElement[min(max(offset, 0), words.count - 1)])
    return elementFirstWord[max(0, element - 1)]
  }

  /// How many words the element holding book word `offset` has.
  public func wordCount(ofElementHolding offset: Int) -> Int {
    guard words.isEmpty == false else { return 0 }
    let element = Int(wordElement[min(max(offset, 0), words.count - 1)])
    let end = element + 1 < elementFirstWord.count ? elementFirstWord[element + 1] : words.count
    return end - elementFirstWord[element]
  }

  /// The ids of the elements spanning book words `range`.
  public func elementIDs(spanning range: ClosedRange<Int>) -> [String] {
    guard words.isEmpty == false else { return [] }
    let lower = Int(wordElement[min(max(range.lowerBound, 0), words.count - 1)])
    let upper = Int(wordElement[min(max(range.upperBound, 0), words.count - 1)])
    return (lower...max(lower, upper)).map { elements[$0].id }
  }

  /// Vocabulary id of a transcript word; -1 for a word the book never uses, which then matches
  /// nothing exactly.
  func id(of word: String) -> Int32 { vocabulary[word] ?? -1 }

  func text(ofWord offset: Int) -> String? {
    guard words.indices.contains(offset) else { return nil }
    return spelling[Int(words[offset])]
  }

  private static func id(of word: String, in vocabulary: inout [String: Int32]) -> Int32 {
    if let id = vocabulary[word] { return id }
    let id = Int32(vocabulary.count)
    vocabulary[word] = id
    return id
  }
}

/// Four consecutive words, by vocabulary id.
struct Shingle: Hashable, Sendable {
  static let length = 4
  let a: Int32
  let b: Int32
  let c: Int32
  let d: Int32

  init(_ words: [Int32], at start: Int) {
    a = words[start]
    b = words[start + 1]
    c = words[start + 2]
    d = words[start + 3]
  }
}
