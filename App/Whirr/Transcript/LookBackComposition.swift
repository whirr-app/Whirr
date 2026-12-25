import AdSkip
import AppModel
import Foundation
import SyncEngine

/// What a Look Back sheet runs on: the recogniser gate shared with ad skip and podcast
/// transcripts, and its own ungated transcriber (the run holds the gate).
/// The text it makes stays in memory (SECURITY.md rule 20).
@MainActor
enum LookBackComposition {
  /// The playback decorator of the account in use, installed by `RuntimePlayback.bind`, so a
  /// streamed book's read is stamped where the player's are. Nil before setup and after the
  /// account's playback retires, when a stream read throws `.signedOut`.
  static var streamCredentials: (any StreamCredentialProviding)?
  /// The device's network, installed beside `streamCredentials`, for the banner's prefetch rule.
  static var networkConditions: (any NetworkConditions)?

  /// Cellular or Low Data Mode. True while nothing is installed, so a streamed book is never
  /// prefetched on a link this cannot see.
  static func isMetered() -> Bool { isMetered(networkConditions) }

  nonisolated static func isMetered(_ conditions: (any NetworkConditions)?) -> Bool {
    conditions?.isConstrainedOrCellular ?? true
  }

  static func dependencies() -> LookBackModel.Dependencies {
    #if DEBUG || PERF_INVESTIGATION
      if UIHarness.isActive { return HarnessSleptThrough.lookBackDependencies }
    #endif
    let transcripts = TranscriptComposition.coordinator
    let installer = SpeechAssetInstaller()
    return LookBackModel.Dependencies(
      coordinator: LookBackCoordinator(
        dependencies: .init(
          gate: TranscriptComposition.gate, transcriber: SpeechEpisodeTranscriber(streamCredentials: streamCredentials),
          yieldTranscripts: { await transcripts?.yieldForLookBack() },
          resumeTranscripts: { await transcripts?.resumeAfterLookBack() },
          isTooHot: { ProcessInfo.processInfo.thermalState == .critical })),
      assetState: { assetState(await installer.state()) },
      installAsset: { try await installer.install() })
  }

  /// A download already under way is offered again: installing joins it.
  nonisolated static func assetState(_ state: SpeechAssetState) -> LookBackModel.AssetState {
    switch state {
    case .unavailable: .unsupported
    case .notInstalled, .downloading: .downloadable
    case .installed: .installed
    }
  }
}
