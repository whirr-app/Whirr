import Foundation

/// Listen from here's first probe: the audio time a book word is
/// probably spoken at. Chapter-relative when the EPUB chapter holding the word pairs with an audio
/// chapter by title; word-relative otherwise. Only ever a first probe, never a result.
public enum PickUpFirstGuess {
  /// One contents entry's title and the book word it starts at.
  public struct BookChapter: Sendable, Equatable {
    public let title: String
    public let firstWord: Int

    public init(title: String, firstWord: Int) {
      self.title = title
      self.firstWord = firstWord
    }
  }

  public struct Guess: Sendable, Equatable {
    public let time: Double
    /// The paired audio chapter's span, when the guess is chapter-relative. Probes stay inside it
    /// until one matches.
    public let chapterSpan: ClosedRange<Double>?
  }

  /// Pairs of (book chapter index, audio chapter index), by normalised title only. Never by order:
  /// an EPUB and a recording can have the same number of entries by coincidence (PU.0). A title
  /// that pairs with more than one entry on the other side pairs with none, and pairs out of order
  /// on either side are dropped.
  public static func pairs(
    book: [BookChapter], audio: [LookBackSource.Chapter]
  ) -> [(book: Int, audio: Int)] {
    let bookKeys = book.map { keys(for: $0.title) }
    let audioKeys = audio.map { keys(for: $0.title) }
    var candidates: [(book: Int, audio: Int)] = []
    for (bookIndex, bookKey) in bookKeys.enumerated() where bookKey.isEmpty == false {
      let matches = audioKeys.indices.filter { audioKeys[$0].isDisjoint(with: bookKey) == false }
      guard matches.count == 1, let audioIndex = matches.first else { continue }
      let back = bookKeys.indices.filter { bookKeys[$0].isDisjoint(with: audioKeys[audioIndex]) == false }
      guard back == [bookIndex] else { continue }
      candidates.append((bookIndex, audioIndex))
    }
    // Keep the longest run increasing on both sides.
    return longestIncreasing(candidates)
  }

  /// The first probe's time for book word `target`.
  public static func guess(
    target: Int, totalWords: Int, book: [BookChapter], audio: [LookBackSource.Chapter],
    duration: Double
  ) -> Guess {
    if let chapter = chapterRelative(
      target: target, totalWords: totalWords, book: book, audio: audio, duration: duration)
    {
      return chapter
    }
    let fraction = totalWords > 0 ? Double(min(max(target, 0), totalWords)) / Double(totalWords) : 0
    return Guess(time: fraction * duration, chapterSpan: nil)
  }

  private static func chapterRelative(
    target: Int, totalWords: Int, book: [BookChapter], audio: [LookBackSource.Chapter],
    duration: Double
  ) -> Guess? {
    let ordered = book.enumerated().sorted { $0.element.firstWord < $1.element.firstWord }
    guard let position = ordered.lastIndex(where: { $0.element.firstWord <= target }) else {
      return nil
    }
    let bookIndex = ordered[position].offset
    guard let pair = pairs(book: book, audio: audio).first(where: { $0.book == bookIndex })
    else { return nil }
    let chapterStart = ordered[position].element.firstWord
    let chapterEnd =
      ordered[(position + 1)...].first(where: { $0.element.firstWord > chapterStart })?
      .element.firstWord ?? totalWords
    let audioStart = audio[pair.audio].start
    let audioEnd =
      audio.map(\.start).filter { $0 > audioStart }.min() ?? duration
    guard chapterEnd > chapterStart, audioEnd > audioStart else { return nil }
    let fraction = Double(target - chapterStart) / Double(chapterEnd - chapterStart)
    return Guess(
      time: audioStart + fraction * (audioEnd - audioStart), chapterSpan: audioStart...audioEnd)
  }

  /// What a title can pair on: its normalised words without a leading "chapter", and, for a title
  /// ending "… Chapter 12", the tail after its last "chapter".
  static func keys(for title: String) -> Set<[String]> {
    var words = BookTextNormaliser.words(title)
    guard words.isEmpty == false else { return [] }
    var keys: Set<[String]> = []
    if let last = words.lastIndex(of: "chapter"), last + 1 < words.count {
      keys.insert(["chapter"] + words[(last + 1)...])
    }
    if words.first == "chapter", words.count > 1 { words.removeFirst() }
    keys.insert(words.first == "chapter" ? words : ["chapter"] + words)
    return keys
  }

  private static func longestIncreasing(_ pairs: [(book: Int, audio: Int)]) -> [(book: Int, audio: Int)] {
    let sorted = pairs.sorted { $0.book < $1.book }
    var length = [Int](repeating: 1, count: sorted.count)
    var previous = [Int](repeating: -1, count: sorted.count)
    for j in sorted.indices {
      for k in 0..<j where sorted[k].audio < sorted[j].audio && length[k] + 1 > length[j] {
        length[j] = length[k] + 1
        previous[j] = k
      }
    }
    guard var k = length.indices.max(by: { length[$0] < length[$1] }) else { return [] }
    var run: [(book: Int, audio: Int)] = []
    while k != -1 {
      run.append(sorted[k])
      k = previous[k]
    }
    return run.reversed()
  }
}
