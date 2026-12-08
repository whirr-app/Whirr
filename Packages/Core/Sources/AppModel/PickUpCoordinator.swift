import AdSkip
import Foundation
import ReaderCore

/// Moves between listening and reading at the same place (pick-up-in-ebook plan): Read from here
/// transcribes the stretch before the playhead and finds it in the book; Listen from here probes
/// the audio until a probe covers the first word on screen. Both run on the shared recogniser as
/// Look Back does, holding it for the whole action.
///
/// Its async members are nonisolated, so matching never runs on the main actor. The transcripts
/// and book text are user content: never log them.
public struct PickUpCoordinator: Sendable {
  /// Seconds before the playhead Read from here transcribes.
  public static let readWindow: Double = 45

  private let lookBack: LookBackCoordinator

  public init(lookBack: LookBackCoordinator) {
    self.lookBack = lookBack
  }

  /// Indexes the publication's text, off the main actor.
  public static func bookText(_ elements: [BookTextElement]) async -> BookText {
    BookText(elements: elements)
  }

  /// The words of the `readWindow` seconds before `playhead`, on the book's clock. Empty when
  /// the source has no audio there. Throws what the transcription throws.
  public func transcript(
    before playhead: Double, source: LookBackSource,
    events: @Sendable (LookBackEvent) async -> Void = { _ in }
  ) async throws -> [TranscriptWord] {
    let window = TimeSpan(start: max(0, playhead - Self.readWindow), end: playhead)
    let segments = LookBackPlan.segments(window: window, tracks: source.tracks)
    guard segments.isEmpty == false else { return [] }
    return try await lookBack.session(events: events) { try await $0.transcribe(segments) }
  }

  /// Read from here's place: `words` found in `book`, hinted by how far through the audio the
  /// playhead is, off the main actor. Nil when the book does not hold them.
  public static func match(
    _ words: [TranscriptWord], in book: BookText, playhead: Double, source: LookBackSource
  ) async -> BookTextMatch? {
    let duration = duration(of: source)
    let hint = duration > 0 ? Int(playhead / duration * Double(book.wordCount)) : nil
    return BookTextMatcher.match(words, in: book, hint: hint)
  }

  /// The book time book word `target` is spoken at, or nil when the probe budget ran out first.
  public func listenFromHere(
    target: Int, book: BookText, chapters: [PickUpFirstGuess.BookChapter], source: LookBackSource,
    events: @Sendable (LookBackEvent) async -> Void = { _ in }
  ) async throws -> Double? {
    let duration = Self.duration(of: source)
    guard duration > 0 else { return nil }
    let guess = PickUpFirstGuess.guess(
      target: target, totalWords: book.wordCount, book: chapters, audio: source.chapters,
      duration: duration)
    var search = ListenFromHereSearch(target: target, guess: guess, duration: duration)
    return try await lookBack.session(events: events) { transcription in
      var step = search.firstStep
      while case .probe(let start) = step {
        let window = TimeSpan(start: start, end: start + ListenFromHereSearch.probeSeconds)
        let words = try await transcription.transcribe(
          LookBackPlan.segments(window: window, tracks: source.tracks))
        step = search.record(BookTextMatcher.match(words, in: book, hint: target))
      }
      if case .found(let time) = step { return time }
      return nil
    }
  }

  static func duration(of source: LookBackSource) -> Double {
    source.tracks.map { $0.startOffset + $0.duration }.max() ?? 0
  }
}
