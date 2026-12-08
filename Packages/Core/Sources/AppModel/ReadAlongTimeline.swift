import AdSkip

/// Which book word was being spoken when, for one read-along session.
/// Anchors are exact pairs from matched windows; times are on the book clock. Pure. The text is
/// user content: never log it.
public struct ReadAlongTimeline: Sendable, Equatable {
  /// An anchor older than this says nothing about the word being spoken.
  public static let anchorMaxAge: Double = 20
  static let defaultWordsPerSecond = 2.7
  private static let joinTolerance = 1e-6

  struct Window: Sendable, Equatable {
    var start: Double
    var end: Double
    var matched: Bool
  }

  struct Anchor: Sendable, Equatable {
    let time: Double
    let word: Int
  }

  private var windows: [Window] = []
  private var anchors: [Anchor] = []
  private var wordsPerSecond = ReadAlongTimeline.defaultWordsPerSecond

  public init() {}

  /// Records a transcribed window: `span` is covered whether or not it matched. A nil match
  /// leaves a gap. Anchors come from the match's exact pairs whose start lies in `span`; anchors
  /// that go backwards in book order within the window are dropped. A span that overlaps an
  /// earlier one replaces it there.
  public mutating func record(window span: TimeSpan, match: BookTextMatch?) {
    guard span.end > span.start else { return }
    cut(span)
    windows.append(Window(start: span.start, end: span.end, matched: match != nil))
    windows.sort { $0.start < $1.start }
    guard let match else { return }
    if let rate = match.wordsPerSecond { wordsPerSecond = rate }
    anchors += Self.anchors(of: match, in: span)
    anchors.sort { $0.time < $1.time }
  }

  /// The book word being spoken at `time`: the last anchor at or before it, provided `time` lies
  /// in a window that matched and the anchor is no older than `anchorMaxAge`.
  public func word(at time: Double) -> Int? {
    guard window(containing: time)?.matched == true, let anchor = anchor(atOrBefore: time),
      time - anchor.time <= Self.anchorMaxAge
    else { return nil }
    return anchor.word
  }

  /// The end of the contiguous covered stretch, matched or not, that contains `time`.
  public func coveredThrough(from time: Double) -> Double? {
    guard let first = window(containing: time) else { return nil }
    var end = first.end
    for next in windows where next.start > first.start && next.start <= end + Self.joinTolerance {
      end = max(end, next.end)
    }
    return end
  }

  /// The book word predicted at `time` from the last anchor at or before it and the measured
  /// words per second.
  public func predictedWord(at time: Double) -> Int? {
    guard let anchor = anchor(atOrBefore: time) else { return nil }
    return anchor.word + Int(max(0, time - anchor.time) * wordsPerSecond)
  }

  // MARK: - Helpers

  private func window(containing time: Double) -> Window? {
    windows.last { $0.start <= time && time < $0.end }
  }

  private func anchor(atOrBefore time: Double) -> Anchor? {
    anchors.last { $0.time <= time }
  }

  private static func anchors(of match: BookTextMatch, in span: TimeSpan) -> [Anchor] {
    var result: [Anchor] = []
    for pair in match.pairs where pair.isExact && pair.start >= span.start && pair.start < span.end {
      if let last = result.last, pair.bookWord <= last.word { continue }
      result.append(Anchor(time: pair.start, word: pair.bookWord))
    }
    return result
  }

  /// Removes `span` from the recorded windows and the anchors in it.
  private mutating func cut(_ span: TimeSpan) {
    anchors.removeAll { $0.time >= span.start && $0.time < span.end }
    windows = windows.flatMap { old -> [Window] in
      guard old.end > span.start, old.start < span.end else { return [old] }
      var kept: [Window] = []
      if old.start < span.start { kept.append(Window(start: old.start, end: span.start, matched: old.matched)) }
      if old.end > span.end { kept.append(Window(start: span.end, end: old.end, matched: old.matched)) }
      return kept
    }
  }
}
