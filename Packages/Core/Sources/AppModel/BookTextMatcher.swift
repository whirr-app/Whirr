import AdSkip
import Foundation
import ReaderCore

/// Where a run of transcript words sits in the book.
public struct BookTextMatch: Sendable, Equatable {
  /// One transcript word placed on one book word.
  public struct Pair: Sendable, Equatable {
    public let bookWord: Int
    /// When the transcript word was spoken, on the transcript's clock.
    public let start: Double
    public let isExact: Bool
  }

  /// The book word aligned to the transcript's last recognised word: where the speech had got to.
  public let landing: Int
  /// The book word aligned to the transcript's first aligned word.
  public let first: Int
  /// The alignment's score per transcript word. A true match scores well above
  /// `BookTextMatcher.confidenceFloor`.
  public let confidence: Double
  /// Aligned words, in transcript order, book offsets increasing.
  public let pairs: [Pair]

  /// When book word `offset` was spoken, from the aligned word at or before it, or nil when the
  /// match does not cover it.
  public func time(ofBookWord offset: Int) -> Double? {
    guard offset >= first, offset <= landing else { return nil }
    let exact = pairs.filter(\.isExact)
    let anchors = exact.isEmpty ? pairs : exact
    guard let before = anchors.last(where: { $0.bookWord <= offset }) ?? anchors.first else {
      return nil
    }
    guard let after = anchors.first(where: { $0.bookWord > before.bookWord }),
      after.bookWord > before.bookWord
    else { return before.start }
    let fraction = Double(offset - before.bookWord) / Double(after.bookWord - before.bookWord)
    return before.start + fraction * (after.start - before.start)
  }

  /// Words per second over the aligned stretch, or nil when it is too short to measure.
  public var wordsPerSecond: Double? {
    guard let head = pairs.first(where: \.isExact), let tail = pairs.last(where: \.isExact),
      tail.start - head.start >= 5, tail.bookWord > head.bookWord
    else { return nil }
    return Double(tail.bookWord - head.bookWord) / (tail.start - head.start)
  }
}

/// Places a run of transcript words in a book's text: a 4-word
/// shingle search finds the region, then a word-level alignment over it places the words, so a
/// misheard name costs one word rather than the landing. Returns nil rather than guess: too few
/// shingles, too little of the transcript covered, two distant candidates with no clear winner, or
/// an alignment too poor to be the same text.
///
/// Pure. The text is user content: never log it.
public enum BookTextMatcher {
  /// Fewest shingles in the chain that finds the region (PU.0: 6).
  static let minimumChain = 6
  /// Least share of the transcript the chain must span (PU.0: 25%).
  static let minimumCoverage = 0.25
  /// Least alignment score per transcript word. In PU.0 true matches scored 0.90 or more and a
  /// different translation's false ones 0.19 or less.
  static let confidenceFloor = 0.5
  /// A shingle more common than this says nothing about position.
  static let maximumOccurrences = 30
  /// Drift allowed between transcript and book gaps along a chain: a fixed part plus a share of
  /// the gap, for dropped and inserted words.
  static let skew = 8.0
  static let skewShare = 0.3
  /// A rival chain this long relative to the best, this far away, is a tie.
  static let tieRatio = 0.8
  static let tieDistance = 2_000

  static let matchScore = 2.0
  static let similarScore = -0.5
  static let substitutionScore = -1.5
  static let gapScore = -1.0

  /// Matches `transcript` against `book`. `hint` is the book word the caller expects, used only to
  /// break a tie between distant candidates.
  public static func match(
    _ transcript: [TranscriptWord], in book: BookText, hint: Int? = nil
  ) -> BookTextMatch? {
    let tokens = BookTextNormaliser.words(of: transcript.map(\.text))
    guard tokens.count >= Shingle.length else { return nil }
    let ids = tokens.map { book.id(of: $0.word) }
    guard let chain = bestChain(ids, in: book, hint: hint) else { return nil }
    let (firstT, firstB) = chain[0]
    let (lastT, lastB) = chain[chain.count - 1]
    let coverage = Double(lastT - firstT + Shingle.length) / Double(tokens.count)
    guard chain.count >= minimumChain, coverage >= minimumCoverage else { return nil }

    let margin = max(20, tokens.count / 2)
    let lower = max(0, firstB - firstT - margin)
    let upper = min(book.wordCount, lastB + (tokens.count - lastT) + margin)
    let (score, aligned) = align(tokens.map(\.word), ids, in: book, from: lower, to: upper)
    let confidence = score / Double(tokens.count)
    guard let head = aligned.first, let tail = aligned.last, confidence >= confidenceFloor
    else { return nil }
    let pairs = aligned.map {
      BookTextMatch.Pair(
        bookWord: $0.book, start: transcript[tokens[$0.token].source].start, isExact: $0.isExact)
    }
    return BookTextMatch(
      landing: tail.book, first: head.book, confidence: confidence, pairs: pairs)
  }

  // MARK: - Region

  /// The longest run of shingle hits increasing in both transcript and book order, with gaps that
  /// agree. Nil when no hit, or when a distant rival is nearly as long and `hint` cannot choose.
  static func bestChain(_ ids: [Int32], in book: BookText, hint: Int?) -> [(Int, Int)]? {
    var hits: [(Int, Int)] = []
    for start in 0...(ids.count - Shingle.length) {
      guard let offsets = book.shingles[Shingle(ids, at: start)],
        offsets.count <= maximumOccurrences
      else { continue }
      hits += offsets.map { (start, Int($0)) }
    }
    guard hits.isEmpty == false else { return nil }
    let chains = chains(of: hits)
    guard var best = chains.first else { return nil }
    let rivals = chains.dropFirst().filter {
      Double($0.count) >= tieRatio * Double(best.count)
        && abs($0[0].1 - best[0].1) > tieDistance
    }
    if rivals.isEmpty == false {
      guard let hint else { return nil }
      let candidates = ([best] + rivals).sorted { abs($0[0].1 - hint) < abs($1[0].1 - hint) }
      // The nearer must be clearly nearer.
      guard abs(candidates[0][0].1 - hint) * 2 <= abs(candidates[1][0].1 - hint) else {
        return nil
      }
      best = candidates[0]
    }
    return best
  }

  /// Disjoint chains, longest first. A quadratic pass over the hits, which a 45-second transcript
  /// keeps to a few thousand.
  static func chains(of unsorted: [(Int, Int)]) -> [[(Int, Int)]] {
    let hits = unsorted.sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
    var best = [Int](repeating: 1, count: hits.count)
    var previous = [Int](repeating: -1, count: hits.count)
    for j in hits.indices {
      let (tj, bj) = hits[j]
      for k in 0..<j {
        let (tk, bk) = hits[k]
        guard tk < tj, bk < bj, best[k] + 1 > best[j] else { continue }
        let dt = Double(tj - tk)
        if abs(Double(bj - bk) - dt) <= skew + skewShare * dt {
          best[j] = best[k] + 1
          previous[j] = k
        }
      }
    }
    var used = Set<Int>()
    var result: [[(Int, Int)]] = []
    for end in hits.indices.sorted(by: { best[$0] > best[$1] }) where used.contains(end) == false {
      var chain: [(Int, Int)] = []
      var k = end
      while k != -1, used.contains(k) == false {
        chain.append(hits[k])
        used.insert(k)
        k = previous[k]
      }
      result.append(chain.reversed())
    }
    return result.sorted { $0.count > $1.count }
  }

  // MARK: - Alignment

  struct Aligned: Equatable {
    let token: Int
    let book: Int
    let isExact: Bool
  }

  /// A fitting alignment: the whole transcript against any stretch of `book[lower..<upper]`, free
  /// to start and end anywhere in the book. Returns the score and the transcript words placed on
  /// book words (matches and substitutions), in order.
  static func align(
    _ words: [String], _ ids: [Int32], in book: BookText, from lower: Int, to upper: Int
  ) -> (Double, [Aligned]) {
    let n = words.count
    let m = max(0, upper - lower)
    guard m > 0 else { return (-Double.infinity, []) }
    // 0 diagonal, 1 transcript gap (up), 2 book gap (left).
    var back = [UInt8](repeating: 0, count: (n + 1) * (m + 1))
    var previousRow = [Double](repeating: 0, count: m + 1)
    var row = [Double](repeating: 0, count: m + 1)
    var similarity = SimilarityTable(words, in: book, from: lower, to: upper)
    for i in 1...n {
      row[0] = previousRow[0] + gapScore
      back[i * (m + 1)] = 1
      let id = ids[i - 1]
      for j in 1...m {
        let bookID = book.words[lower + j - 1]
        let step: Double
        if id >= 0, id == bookID {
          step = matchScore
        } else if similarity.isSimilar(token: i - 1, column: j - 1) {
          step = similarScore
        } else {
          step = substitutionScore
        }
        let diagonal = previousRow[j - 1] + step
        let up = previousRow[j] + gapScore
        let left = row[j - 1] + gapScore
        if diagonal >= up, diagonal >= left {
          row[j] = diagonal
          back[i * (m + 1) + j] = 0
        } else if up >= left {
          row[j] = up
          back[i * (m + 1) + j] = 1
        } else {
          row[j] = left
          back[i * (m + 1) + j] = 2
        }
      }
      swap(&previousRow, &row)
    }
    // `previousRow` now holds the last row. Free end in the book.
    var j = previousRow.indices.max(by: { previousRow[$0] < previousRow[$1] }) ?? 0
    let score = previousRow[j]
    var i = n
    var aligned: [Aligned] = []
    while i > 0 {
      if j == 0 {
        i -= 1
        continue
      }
      switch back[i * (m + 1) + j] {
      case 0:
        aligned.append(
          Aligned(token: i - 1, book: lower + j - 1, isExact: ids[i - 1] == book.words[lower + j - 1]))
        i -= 1
        j -= 1
      case 1: i -= 1
      default: j -= 1
      }
    }
    return (score, aligned.reversed())
  }

  /// `isSimilar` over an alignment's grid. The grid asks it of every transcript word against every
  /// book word in the region, and asked naively, the string work and the edit distance behind each
  /// answer were nearly all of a match's cost: on a read-along window, most of a second of CPU.
  /// So each distinct word and spelling is measured once, each distinct pair is answered once, and
  /// the edit distance stops as soon as it passes two, in buffers reused across the grid.
  struct SimilarityTable {
    /// A word as `isSimilar` measures it.
    private struct Measured {
      let characters: Int
      let prefix: Substring
      let bytes: [UInt8]

      init(_ word: String) {
        characters = word.count
        prefix = word.prefix(3)
        bytes = Array(word.utf8)
      }
    }

    private let words: [Measured]
    private let spellings: [Measured]
    /// The distinct word each transcript token is, and the distinct spelling at each column.
    private let row: [Int]
    private let column: [Int]
    /// Row-major over distinct words by distinct spellings: 0 not yet asked, 1 similar, 2 not.
    private var answers: [UInt8]
    private var previous: [Int] = []
    private var current: [Int] = []

    init(_ tokens: [String], in book: BookText, from lower: Int, to upper: Int) {
      var wordIndex: [String: Int] = [:]
      var words: [Measured] = []
      row = tokens.map { token in
        if let index = wordIndex[token] { return index }
        wordIndex[token] = words.count
        words.append(Measured(token))
        return words.count - 1
      }
      var spellingIndex: [Int32: Int] = [:]
      var spellings: [Measured] = []
      column = (lower..<max(lower, upper)).map { offset in
        let id = book.words[offset]
        if let index = spellingIndex[id] { return index }
        spellingIndex[id] = spellings.count
        spellings.append(Measured(book.spelling[Int(id)]))
        return spellings.count - 1
      }
      self.words = words
      self.spellings = spellings
      answers = [UInt8](repeating: 0, count: words.count * spellings.count)
    }

    /// Whether transcript token `token` is similar to the book word in column `column`, counted
    /// from the table's lower bound.
    mutating func isSimilar(token: Int, column: Int) -> Bool {
      let r = row[token]
      let c = self.column[column]
      let slot = r * spellings.count + c
      if answers[slot] == 0 {
        answers[slot] = similar(words[r], spellings[c]) ? 1 : 2
      }
      return answers[slot] == 1
    }

    /// `BookTextMatcher.isSimilar` on measured words.
    private mutating func similar(_ a: Measured, _ b: Measured) -> Bool {
      if a.characters >= 3, b.characters >= 3, a.prefix == b.prefix { return true }
      guard max(a.characters, b.characters) > 3, abs(a.characters - b.characters) <= 2 else {
        return false
      }
      return withinTwoEdits(a.bytes, b.bytes)
    }

    /// `editDistance(a, b) <= 2`, giving up once a whole row of the distance table is past two:
    /// a row's least value never falls further down the table.
    ///
    /// Plain index loops over buffers: this runs for most cells of the grid, and generic
    /// iteration here costs more than the arithmetic.
    private mutating func withinTwoEdits(_ a: [UInt8], _ b: [UInt8]) -> Bool {
      let width = b.count + 1
      if previous.count < width {
        previous = [Int](repeating: 0, count: width)
        current = [Int](repeating: 0, count: width)
      }
      return a.withUnsafeBufferPointer { a in
        b.withUnsafeBufferPointer { b in
          previous.withUnsafeMutableBufferPointer { previous in
            current.withUnsafeMutableBufferPointer { current in
              Self.withinTwoEdits(a, b, previous.baseAddress!, current.baseAddress!)
            }
          }
        }
      }
    }

    private static func withinTwoEdits(
      _ a: UnsafeBufferPointer<UInt8>, _ b: UnsafeBufferPointer<UInt8>,
      _ previousRow: UnsafeMutablePointer<Int>, _ currentRow: UnsafeMutablePointer<Int>
    ) -> Bool {
      var previous = previousRow
      var current = currentRow
      var j = 0
      while j <= b.count {
        previous[j] = j
        j += 1
      }
      var i = 0
      while i < a.count {
        current[0] = i + 1
        var least = current[0]
        let ca = a[i]
        j = 0
        while j < b.count {
          var value = previous[j] + (ca == b[j] ? 0 : 1)
          if previous[j + 1] + 1 < value { value = previous[j + 1] + 1 }
          if current[j] + 1 < value { value = current[j] + 1 }
          current[j + 1] = value
          if value < least { least = value }
          j += 1
        }
        if least > 2 { return false }
        swap(&previous, &current)
        i += 1
      }
      return previous[b.count] <= 2
    }
  }

  /// Words that sound or spell alike: a shared first three letters, or within two edits.
  static func isSimilar(_ a: String, _ b: String) -> Bool {
    if a.count >= 3, b.count >= 3, a.prefix(3) == b.prefix(3) { return true }
    guard max(a.count, b.count) > 3, abs(a.count - b.count) <= 2 else { return false }
    return editDistance(Array(a.utf8), Array(b.utf8)) <= 2
  }

  static func editDistance(_ a: [UInt8], _ b: [UInt8]) -> Int {
    var previous = Array(0...b.count)
    for (i, ca) in a.enumerated() {
      var current = [i + 1]
      for (j, cb) in b.enumerated() {
        current.append(min(previous[j + 1] + 1, current[j] + 1, previous[j] + (ca == cb ? 0 : 1)))
      }
      previous = current
    }
    return previous[b.count]
  }
}
