import AppModel
import Foundation
import Persistence
import WatchProtocol

/// The Watch half of podcasts-only mode (ADR 0022): no account graph binds, but a Watch playing a
/// received episode is still asked to pause before the phone starts, and its listens still wait
/// for the phone's own session on that episode to end.
extension WatchCompanionRuntime {
  /// Called by the podcasts-only composition after its `unbind()`. A phone start goes through
  /// `authorizePhoneStart`, where only the native gate is composed, and the phone's playback is
  /// followed so a resume asks the Watch to pause and a held Watch listen is applied once the phone
  /// stops.
  func bindPodcastsOnly(actions: CompanionPlaybackActions, playback: PlaybackModel) {
    self.playback = playback
    companionHandoff = CompanionPlaybackHandoff(playback: playback, actions: actions)
    nativeStartGate = makeNativeStartGate()
    playback.authorizePlaybackStart = { [weak self] itemID, episodeID in
      guard let self else { return .allowed(position: nil) }
      return await self.authorizePhoneStart(itemID: itemID, episodeID: episodeID)
    }
    let states = Observations { [weak playback] in
      playback.map { PhonePlayback(isPlaying: $0.phase == .playing, episodeID: $0.loadedEpisodeID) }
    }
    podcastsOnlyPlayback = Task { [weak self] in
      var wasPlaying = false
      for await state in states {
        guard let self, let state else { return }
        if state.isPlaying, !wasPlaying { self.nativeStartGate?.askOnResume() }
        wasPlaying = state.isPlaying
        // The active-episode tracker the inbox reads is cleared by the RSS coordinator after the
        // phase changes, so the held listen is weighed on a later turn.
        await Task.yield()
        await self.nativeProgressInbox?.phoneSessionEnded()
      }
    }
    // A report delivered before the database could check its stamp was dropped; read it again now
    // that the gate exists, as `bind` does for an account.
    bridge.replayReceivedPlayingReport()
  }

  /// A playing report under a device stamp counts only for the install this phone's copies are
  /// for; a report from a previous install, or before any inventory named one, is dropped.
  func storeDevicePlayingReport(_ report: WatchPlayingReport) {
    Task { @MainActor [weak self] in
      guard let database = DatabaseHardware.sharedIfAvailable(),
        let installID = try? await RSSWatchCopyStore(database: database).setState().watchInstallID,
        let expected = try? WatchAccountStamp.device(installID: installID),
        report.accountStamp == expected, let self
      else { return }
      if let held = self.nativePlayingReport, held.observedAt > report.observedAt { return }
      self.nativePlayingReport = report
      self.noteNativeTakeover(report)
    }
  }

  /// The newest of the account's and the install's playing reports, for the native start gate.
  var nativeGateReport: WatchPlayingReport? {
    [playingReport, nativePlayingReport].compactMap { $0 }.max { $0.observedAt < $1.observedAt }
  }
}

/// What the podcasts-only gates follow in the phone's playback.
private struct PhonePlayback: Equatable {
  let isPlaying: Bool
  let episodeID: String?
}
