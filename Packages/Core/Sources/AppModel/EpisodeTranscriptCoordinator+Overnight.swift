import AdSkip
import Foundation
import Persistence

/// What one overnight run did: counts and seconds only, never an episode's words.
public struct OvernightTranscriptionReport: Sendable, Equatable {
  public enum Ending: Sendable, Equatable {
    /// Every episode it was given is transcribed, gone or failed.
    case finished
    /// It reached the night's audio allowance.
    case capReached
    /// Ad skip, Look Back or the listener wanted the recogniser.
    case preempted
    /// The recogniser would not start or run in the background: try again next run.
    case refused
    /// The task was cancelled, usually at expiry.
    case stopped
  }

  public var ending: Ending
  /// The episodes a filler session ran on, in order.
  public var started: [AdSkipEpisodeIdentity]
  /// Episodes it finished.
  public var completed: Int
  /// Seconds of audio newly covered by filler sessions.
  public var audioSeconds: Double

  public init(
    ending: Ending, started: [AdSkipEpisodeIdentity] = [], completed: Int = 0,
    audioSeconds: Double = 0
  ) {
    self.ending = ending
    self.started = started
    self.completed = completed
    self.audioSeconds = audioSeconds
  }
}

/// How many analysable downloads have a complete transcript, for the Reduce Ads page.
public struct TranscribedDownloads: Sendable, Equatable {
  public var transcribed: Int
  public var total: Int

  public init(transcribed: Int, total: Int) {
    self.transcribed = transcribed
    self.total = total
  }
}

/// One overnight run's state while it lasts.
struct OvernightRun {
  var queue: [AdSkipEpisodeIdentity]
  let audioSecondsAllowed: Double
  let continuation: CheckedContinuation<OvernightTranscriptionReport, Never>
  var ending: OvernightTranscriptionReport.Ending?
  var startedEpisodes: [AdSkipEpisodeIdentity] = []
  var completed = 0
  var audioSeconds = 0.0

  mutating func started(_ identity: AdSkipEpisodeIdentity) {
    if startedEpisodes.contains(identity) == false { startedEpisodes.append(identity) }
  }

  mutating func finished(_ identity: AdSkipEpisodeIdentity) {
    guard queue.contains(identity) else { return }
    queue.removeAll { $0 == identity }
    completed += 1
  }

  mutating func dropped(_ identity: AdSkipEpisodeIdentity) {
    queue.removeAll { $0 == identity }
  }

  /// The first reason to stop wins.
  mutating func end(_ ending: OvernightTranscriptionReport.Ending) {
    if self.ending == nil { self.ending = ending }
  }

  var report: OvernightTranscriptionReport {
    OvernightTranscriptionReport(
      ending: ending ?? .finished, started: startedEpisodes, completed: completed,
      audioSeconds: audioSeconds)
  }
}

/// Overnight transcription: full transcripts of downloads as low-priority filler inside ad
/// skip's overnight processing task, after ad skip has drained.
extension EpisodeTranscriptCoordinator {
  /// Transcribes `episodes` in order while the task runs, as filler below every other claimant of
  /// the recogniser, and returns once the run ends: every episode done, `audioSecondsAllowed`
  /// reached, another claimant waiting, a background refusal, or cancellation. A cancelled run
  /// returns only after its session's checkpoint is saved. The listener's own requests still go
  /// first, and run in the background for as long as the run lasts.
  ///
  /// The grant never sets `isForeground`, so a background failure is a refusal, not a failed file.
  /// Waits for the first cleanup pass on a cold launch. A second call while one runs returns
  /// `.stopped` at once.
  public func transcribeOvernight(
    _ episodes: [AdSkipEpisodeIdentity], audioSecondsAllowed: Double
  ) async -> OvernightTranscriptionReport {
    guard overnight == nil else { return OvernightTranscriptionReport(ending: .stopped) }
    await listenForContention()
    var unique: [AdSkipEpisodeIdentity] = []
    for identity in episodes where unique.contains(identity) == false { unique.append(identity) }
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        overnight = OvernightRun(
          queue: unique, audioSecondsAllowed: audioSecondsAllowed, continuation: continuation)
        if Task.isCancelled { overnight?.end(.stopped) }
        pump()
      }
    } onCancel: {
      Task { await self.stopOvernight() }
    }
  }

  /// Whether an overnight run is in progress.
  public var isTranscribingOvernight: Bool { overnight != nil }

  /// The identities, in order, that are analysable local episodes without a complete transcript:
  /// what an overnight run could still do. Nil until the first cleanup pass has read what is saved,
  /// so a cold launch does not take a complete transcript for a missing one.
  public func incompleteTranscripts(
    among identities: [AdSkipEpisodeIdentity]
  ) -> [AdSkipEpisodeIdentity]? {
    guard hasSwept else { return nil }
    return identities.filter { isEligible($0) && summaries[$0]?.state != .complete }
  }

  /// The analysable downloads and how many are fully transcribed; nil until the first cleanup.
  public func transcribedDownloads() -> TranscribedDownloads? {
    guard hasSwept else { return nil }
    let eligible = localEpisodes.keys.filter(isEligible)
    return TranscribedDownloads(
      transcribed: eligible.filter { summaries[$0]?.state == .complete }.count,
      total: eligible.count)
  }

  /// Drops what the run can no longer do, and ends it once it is over. Called from `pump()`
  /// whenever no session runs.
  func settleOvernight() {
    guard var run = overnight else { return }
    run.queue.removeAll { isEligible($0) == false || summaries[$0]?.state == .complete }
    overnight = run
    guard run.ending != nil || run.queue.isEmpty else { return }
    completeOvernight()
  }

  /// New coverage from a filler session counts toward the night's allowance; reaching it ends the
  /// run at a checkpoint.
  func countOvernightCoverage(_ seconds: Double, of identity: AdSkipEpisodeIdentity) {
    guard let running, running.identity == identity, running.claimant == .filler,
      var run = overnight
    else { return }
    run.audioSeconds += seconds
    if run.audioSeconds >= run.audioSecondsAllowed {
      run.end(.capReached)
      running.task.cancel()
    }
    overnight = run
  }

  private func completeOvernight() {
    guard let run = overnight else { return }
    overnight = nil
    run.continuation.resume(returning: run.report)
    // A listener's request that ran under the grant stops now, as it would have on backgrounding.
    checkpointIfNotLive()
  }

  /// Cancellation, usually expiry: a filler or background session stops at a checkpoint and the
  /// run returns once it is saved. A listener session in the foreground, or under a listener
  /// grant, keeps running.
  private func stopOvernight() {
    guard overnight != nil else { return }
    overnight?.end(.stopped)
    let isListenerHeld = isForeground || listenerGrant != nil
    if let running, running.claimant == .filler || isListenerHeld == false {
      running.task.cancel()
    } else {
      completeOvernight()
    }
  }

  /// Another claimant is waiting behind a filler session: stop it at a checkpoint and end the run,
  /// so ad skip drains before the next one.
  private func fillerContended() {
    guard let running, running.claimant == .filler else { return }
    overnight?.end(.preempted)
    running.task.cancel()
  }

  private func listenForContention() async {
    guard isListeningForContention == false else { return }
    isListeningForContention = true
    await dependencies.gate.onFillerContention { [weak self] in
      Task { await self?.fillerContended() }
    }
  }
}
