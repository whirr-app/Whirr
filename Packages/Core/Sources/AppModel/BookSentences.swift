import ReaderCore

/// Which highlight target holds a book word: a sentence id where the renderer's sentences agree
/// with the book's word count for that element, else the element id (paragraph fallback)
///. Pure. The text is user content: never log it.
public struct BookSentences: Sendable, Equatable {
  private struct Start: Sendable, Equatable {
    let word: Int
    let id: String
  }

  private enum Entry: Sendable, Equatable {
    /// Sentence starts, as word offsets within the element, ascending.
    case sentences([Start])
    case fallback
  }

  private var entries: [String: Entry] = [:]

  public init() {}

  public var agreeingElementCount: Int {
    entries.values.filter { if case .sentences = $0 { true } else { false } }.count
  }

  public var fallbackElementCount: Int { entries.count - agreeingElementCount }

  /// Adds one element's sentences, replacing any earlier entry for it. Each sentence is
  /// normalised as `BookText` normalises element text; when the counts sum to the element's word
  /// count, each sentence's first word is recorded, otherwise the element is a fallback.
  public mutating func add(elementID: String, sentences: [BookTextSentence], in text: BookText) {
    let expected = Self.wordCount(ofElement: elementID, in: text)
    var starts: [Start] = []
    var total = 0
    for sentence in sentences {
      let count = BookTextNormaliser.words(sentence.text).count
      guard count > 0 else { continue }
      starts.append(Start(word: total, id: sentence.id))
      total += count
    }
    entries[elementID] = expected > 0 && total == expected ? .sentences(starts) : .fallback
  }

  public func contains(elementID: String) -> Bool { entries[elementID] != nil }

  /// The target for book word `offset`: the sentence holding it, the element id for a fallback
  /// element, nil when the word's element has not been added or `offset` is out of range.
  public func target(ofWord offset: Int, in text: BookText) -> String? {
    guard offset >= 0, offset < text.wordCount, let place = text.location(ofWord: offset),
      let entry = entries[place.elementID]
    else { return nil }
    switch entry {
    case .fallback: return place.elementID
    case .sentences(let starts): return starts.last { $0.word <= place.wordOffset }?.id
    }
  }

  /// How far book word `offset` is through its target, from 0 at the target's first word. Nil
  /// when `target(ofWord:in:)` would be.
  public func progress(ofWord offset: Int, in text: BookText) -> Double? {
    guard offset >= 0, offset < text.wordCount, let place = text.location(ofWord: offset),
      let entry = entries[place.elementID]
    else { return nil }
    let elementCount = text.wordCount(ofElementHolding: offset)
    var start = 0
    var end = elementCount
    if case .sentences(let starts) = entry {
      guard let index = starts.lastIndex(where: { $0.word <= place.wordOffset }) else { return nil }
      start = starts[index].word
      if index + 1 < starts.count { end = starts[index + 1].word }
    }
    guard end > start else { return nil }
    return Double(place.wordOffset - start) / Double(end - start)
  }

  private static func wordCount(ofElement id: String, in text: BookText) -> Int {
    guard let start = text.wordOffset(of: BookTextLocation(elementID: id, wordOffset: 0)),
      text.location(ofWord: start)?.elementID == id
    else { return 0 }
    return text.wordCount(ofElementHolding: start)
  }
}
