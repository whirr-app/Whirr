import AdSkip
import Foundation

/// What a Look Back run reports while it works.
public enum LookBackEvent: Sendable, Equatable {
  /// Queued at the shared recogniser behind another analysis.
  case waiting
  /// Holds the recogniser.
  case started
  /// `segment` has landed: every word so far, on the book's clock, earliest first.
  case chunk(LookBackSegment, words: [TranscriptWord])
}

/// Look Back stopped because the device reached critical thermal state.
public struct LookBackTooHot: Error, Equatable {
  public init() {}
}

/// Runs a Look Back window's chunks on the shared recogniser. It takes the gate once for the whole run, so no ad-skip call slips in between chunks,
/// and calls the ungated transcriber. A running podcast transcript session is asked to make way
/// first and to resume afterwards, however the run ends.
///
/// The text is user content: never log it.
public struct LookBackCoordinator: Sendable {
  public struct Dependencies: Sendable {
    public var gate: TranscriberGate
    /// The ungated transcriber: the run already holds the gate.
    public var transcriber: any EpisodeTranscribing
    public var yieldTranscripts: @Sendable () async -> Void
    public var resumeTranscripts: @Sendable () async -> Void
    /// Checked before each chunk: Look Back ignores Low Power Mode and charging, and stops only
    /// at critical thermal state.
    public var isTooHot: @Sendable () -> Bool

    public init(
      gate: TranscriberGate, transcriber: any EpisodeTranscribing,
      yieldTranscripts: @escaping @Sendable () async -> Void = {},
      resumeTranscripts: @escaping @Sendable () async -> Void = {},
      isTooHot: @escaping @Sendable () -> Bool = { false }
    ) {
      self.gate = gate
      self.transcriber = transcriber
      self.yieldTranscripts = yieldTranscripts
      self.resumeTranscripts = resumeTranscripts
      self.isTooHot = isTooHot
    }
  }

  private let dependencies: Dependencies

  public init(dependencies: Dependencies) {
    self.dependencies = dependencies
  }

  /// Transcribes `chunks` (newest first) and joins each, as it lands, before `words`. Returns
  /// every word, earliest first. Throws `CancellationError` when cancelled, after the gate is
  /// released; words already reported stay valid.
  public func run(
    _ chunks: [LookBackSegment], before words: [TranscriptWord],
    events: @Sendable (LookBackEvent) async -> Void
  ) async throws -> [TranscriptWord] {
    try await run(chunks, from: words, events: events) { Self.join($0, before: $1) }
  }

  /// Transcribes `chunks` (oldest first) and joins each, as it lands, after `words`. A repeat at
  /// the join is dropped from the new chunk, never from words already reported.
  public func run(
    _ chunks: [LookBackSegment], after words: [TranscriptWord],
    events: @Sendable (LookBackEvent) async -> Void
  ) async throws -> [TranscriptWord] {
    try await run(chunks, from: words, events: events) { Self.join($0, after: $1) }
  }

  private func run(
    _ chunks: [LookBackSegment], from words: [TranscriptWord],
    events: @Sendable (LookBackEvent) async -> Void,
    join: ([TranscriptWord], [TranscriptWord]) -> [TranscriptWord]
  ) async throws -> [TranscriptWord] {
    guard chunks.isEmpty == false else { return words }
    return try await session(events: events) { transcription in
      var joined = words
      for chunk in chunks {
        joined = join(try await transcription.transcribe(chunk), joined)
        await events(.chunk(chunk, words: joined))
      }
      return joined
    }
  }

  /// Holds the recogniser for the whole of `body`, which may transcribe as many segments as it
  /// likes: Listen from here's probes, each placed after the last is matched, with no ad-skip call
  /// or transcript session let in between. Yields and resumes the transcript session, and acquires
  /// and releases the gate, once. Throws `CancellationError` when cancelled, after the gate is
  /// released.
  public func session<Result: Sendable>(
    events: @Sendable (LookBackEvent) async -> Void,
    body: (LookBackTranscription) async throws -> Result
  ) async throws -> Result {
    await dependencies.yieldTranscripts()
    do {
      await events(.waiting)
      try await dependencies.gate.acquire(for: .lookBack)
    } catch {
      await dependencies.resumeTranscripts()
      throw error
    }
    do {
      await events(.started)
      let result = try await body(
        LookBackTranscription(
          transcriber: dependencies.transcriber, isTooHot: dependencies.isTooHot))
      await finish()
      return result
    } catch {
      await finish()
      throw error
    }
  }

  private func finish() async {
    await dependencies.gate.release()
    await dependencies.resumeTranscripts()
  }

  /// Puts an earlier chunk's words before the later ones, dropping the earlier chunk's last word
  /// when the later chunk's first word is a second recognition of it.
  static func join(_ earlier: [TranscriptWord], before later: [TranscriptWord]) -> [TranscriptWord] {
    var earlier = earlier
    if let last = earlier.last, let first = later.first, TranscriptJoin.repeats(first, last) {
      earlier.removeLast()
    }
    return earlier + later
  }

  /// Puts a later chunk's words after the earlier ones, dropping the later chunk's first word when
  /// it is a second recognition of the earlier words' last.
  static func join(_ later: [TranscriptWord], after earlier: [TranscriptWord]) -> [TranscriptWord] {
    var later = later
    if let first = later.first, let last = earlier.last, TranscriptJoin.repeats(first, last) {
      later.removeFirst()
    }
    return earlier + later
  }
}

/// One segment at a time on a recogniser the caller already holds: only inside
/// `LookBackCoordinator.session`.
public struct LookBackTranscription: Sendable {
  let transcriber: any EpisodeTranscribing
  let isTooHot: @Sendable () -> Bool
  /// What a hot device throws: Look Back's error, or read-along's for its stricter threshold.
  var tooHot: any Error = LookBackTooHot()

  /// The segment's words on the book's clock. Checks cancellation and thermal state first.
  public func transcribe(_ segment: LookBackSegment) async throws -> [TranscriptWord] {
    try Task.checkCancellation()
    if isTooHot() { throw tooHot }
    let transcript = try await transcriber.transcript(
      ofFileAt: segment.fileURL, windows: [segment.localWindow])
    try Task.checkCancellation()
    return transcript.words.map {
      TranscriptWord(
        text: $0.text, start: $0.start + segment.startOffset, end: $0.end + segment.startOffset)
    }
  }

  /// The words of a stretch of book time that may cross files, joined, earliest first.
  public func transcribe(_ segments: [LookBackSegment]) async throws -> [TranscriptWord] {
    var words: [TranscriptWord] = []
    for segment in segments {
      words = LookBackCoordinator.join(try await transcribe(segment), after: words)
    }
    return words
  }
}
