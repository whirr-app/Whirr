import AdSkip
import Foundation

/// Read-along stopped because the device reached serious thermal state.
public struct ReadAlongTooHot: Error, Equatable {
  public init() {}
}

/// One burst's cost, for the device pass to read. Numbers only: it carries
/// no words, book or position, so it may be logged.
public struct ReadAlongBurstReport: Sendable, Equatable {
  /// Seconds of audio the burst transcribed.
  public let audioSeconds: Double
  /// Seconds the recogniser was busy with it.
  public let recognitionSeconds: Double
  /// Seconds spent queued at the gate first.
  public let waitSeconds: Double

  public init(audioSeconds: Double, recognitionSeconds: Double, waitSeconds: Double) {
    self.audioSeconds = audioSeconds
    self.recognitionSeconds = recognitionSeconds
    self.waitSeconds = waitSeconds
  }
}

/// Runs read-along's bursts on the shared recogniser. Unlike `LookBackCoordinator.session`, it
/// yields the podcast transcript session once for the whole time it follows, but takes the gate
/// one burst at a time, so a waiting ad-skip call runs between bursts. `stop()` resumes
/// transcripts exactly once, whatever route ends following.
///
/// The words are user content: never log them.
public actor ReadAlongCoordinator {
  public struct Dependencies: Sendable {
    public var gate: TranscriberGate
    /// The ungated transcriber: each burst holds the gate itself.
    public var transcriber: any EpisodeTranscribing
    public var yieldTranscripts: @Sendable () async -> Void
    public var resumeTranscripts: @Sendable () async -> Void
    /// Serious thermal state or above. Checked before each burst and each of its segments.
    public var isTooHot: @Sendable () -> Bool
    public var report: @Sendable (ReadAlongBurstReport) -> Void

    public init(
      gate: TranscriberGate, transcriber: any EpisodeTranscribing,
      yieldTranscripts: @escaping @Sendable () async -> Void = {},
      resumeTranscripts: @escaping @Sendable () async -> Void = {},
      isTooHot: @escaping @Sendable () -> Bool = { false },
      report: @escaping @Sendable (ReadAlongBurstReport) -> Void = { _ in }
    ) {
      self.gate = gate
      self.transcriber = transcriber
      self.yieldTranscripts = yieldTranscripts
      self.resumeTranscripts = resumeTranscripts
      self.isTooHot = isTooHot
      self.report = report
    }
  }

  private let dependencies: Dependencies
  private var isYielding = false

  public init(dependencies: Dependencies) {
    self.dependencies = dependencies
  }

  /// Asks a running transcript session to make way until `stop()`. A second start does nothing.
  public func start() async {
    guard isYielding == false else { return }
    isYielding = true
    await dependencies.yieldTranscripts()
  }

  /// Lets transcript sessions run again. Does nothing unless started.
  public func stop() async {
    guard isYielding else { return }
    isYielding = false
    await dependencies.resumeTranscripts()
  }

  /// The words of one burst's segments on the book's clock, earliest first, holding the gate for
  /// the burst alone. Throws `CancellationError` when cancelled and `ReadAlongTooHot` when hot,
  /// always after the gate is released.
  public nonisolated func transcribe(_ segments: [LookBackSegment]) async throws -> [TranscriptWord] {
    try Task.checkCancellation()
    if dependencies.isTooHot() { throw ReadAlongTooHot() }
    let clock = ContinuousClock()
    let queued = clock.now
    try await dependencies.gate.acquire(for: .readAlong)
    let started = clock.now
    do {
      let words = try await transcription.transcribe(segments)
      await dependencies.gate.release()
      dependencies.report(
        ReadAlongBurstReport(
          audioSeconds: segments.reduce(0) { $0 + $1.localWindow.end - $1.localWindow.start },
          recognitionSeconds: Self.seconds(started.duration(to: clock.now)),
          waitSeconds: Self.seconds(queued.duration(to: started))))
      return words
    } catch {
      await dependencies.gate.release()
      throw error
    }
  }

  private nonisolated var transcription: LookBackTranscription {
    LookBackTranscription(
      transcriber: dependencies.transcriber, isTooHot: dependencies.isTooHot,
      tooHot: ReadAlongTooHot())
  }

  private static func seconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
  }
}
