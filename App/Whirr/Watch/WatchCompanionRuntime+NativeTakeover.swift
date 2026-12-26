import AppModel
import Foundation
import SyncEngine
import WatchProtocol

/// The Watch playing on with a received RSS episode this phone has loaded and paused. As for an
/// Audiobookshelf title, the Watch only asks a playing phone to pause, so the phone learns it here.
/// Without this the episode stays claimed by the paused session: the Watch's listen is held back,
/// and the phone's next Play carries on from its own old place.
extension WatchCompanionRuntime {
  /// The Watch says it is on the loaded episode. No dates are compared: a phone that lets go starts
  /// its next Play from the stored row, and the row's own rules decide whose listen is newer.
  func noteNativeTakeover(_ report: WatchPlayingReport) {
    guard !bridge.commandScope.isRecent, let named = report.nativeSelection, let loaded = loadedOnPhone,
      WatchNativeStartGate.nativeSelection(itemID: loaded.itemID, episodeID: loaded.episodeID) == named
    else { return }
    runTakeover { [weak self] in
      guard let self, await self.release(loaded) else { return }
      await self.nativeProgressInbox?.phoneSessionEnded()
    }
  }

  /// A Watch listen has arrived for `episodeId`. The report above can miss it: only the latest one is
  /// delivered, and a Watch that closed the episode names none.
  func releasePausedEpisode(_ episodeId: Int64, onPhone: PodcastCloudPlayback) async {
    guard onPhone == .paused(episodeId), let loaded = loadedOnPhone else { return }
    await release(loaded)
  }

  private var loadedOnPhone: CompanionSelection? {
    playback.flatMap { Self.selectionReader($0)() }
  }

  @discardableResult
  private func release(_ loaded: CompanionSelection) async -> Bool {
    await companionHandoff?.peerTookOver(itemID: loaded.itemID, episodeID: loaded.episodeID) ?? false
  }
}
