import AdSkip
import AppModel
import CoreSupport
import Foundation
import os

/// What Read Along runs on: the recogniser gate shared with Look Back, ad
/// skip and podcast transcripts, its own ungated transcriber (each burst holds the gate), and the
/// player's audio. A new coordinator per reader, so its yield of podcast transcripts ends with it.
@MainActor
enum ReadAlongComposition {
  nonisolated private static let log = CoreLogging.logger(category: "ReadAlong")

  static func dependencies(playback: PlaybackModel) -> ReadAlongDependencies {
    #if DEBUG || PERF_INVESTIGATION
      if UIHarness.isActive {
        return ReadAlongDependencies(
          coordinator: ReadAlongCoordinator(
            dependencies: .init(gate: TranscriberGate(), transcriber: HarnessCannedTranscriber())),
          playback: PlaybackReadAlongAudio(playback: playback))
      }
    #endif
    let transcripts = TranscriptComposition.coordinator
    return ReadAlongDependencies(
      coordinator: ReadAlongCoordinator(
        dependencies: .init(
          gate: TranscriptComposition.gate, transcriber: SpeechEpisodeTranscriber(),
          yieldTranscripts: { await transcripts?.yieldForLookBack() },
          resumeTranscripts: { await transcripts?.resumeAfterLookBack() },
          isTooHot: { isTooHot(ProcessInfo.processInfo.thermalState) },
          report: report)),
      playback: PlaybackReadAlongAudio(playback: playback))
  }

  /// Following runs for an hour, so it stops at serious, not critical as Look Back does.
  nonisolated static func isTooHot(_ state: ProcessInfo.ThermalState) -> Bool {
    state == .serious || state == .critical
  }

  /// The device pass reads duty from these. Numbers only: no words, book
  /// or position (SECURITY.md rule 20).
  nonisolated private static func report(_ burst: ReadAlongBurstReport) {
    log.notice(
      "burst audio=\(burst.audioSeconds, format: .fixed(precision: 1), privacy: .public)s recognition=\(burst.recognitionSeconds, format: .fixed(precision: 2), privacy: .public)s wait=\(burst.waitSeconds, format: .fixed(precision: 2), privacy: .public)s"
    )
  }
}
