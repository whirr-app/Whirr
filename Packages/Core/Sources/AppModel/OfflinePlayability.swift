import Persistence
import SyncEngine

/// Whether a title cannot play because the device is offline. One rule, shared by the dimmed
/// cards and the play gate so the two never disagree.
///
/// Only a confirmed absence of any network path counts. A believed server outage
/// (`.serverUnreachable`) stays latched until a request or probe succeeds, so it can outlive the
/// outage by minutes; treating it as offline would dim and refuse titles that would play.
public enum OfflinePlayability {
  public static func isUnplayable(
    reachability: ServerReachability,
    audioPresence: ItemDownloadPresence,
    hasResolvedPresence: Bool
  ) -> Bool {
    guard case .unreachable(.noNetworkPath, _) = reachability, hasResolvedPresence else {
      return false
    }
    switch audioPresence {
    // `.partial` streams the missing parts, so it needs the network as much as `.none` does.
    case .none, .partial: return true
    // `.deleting` is left to `resolveSource`, which plays what remains or refuses on its own.
    case .completed, .deleting: return false
    }
  }

  /// The start gate's predicate (`PlaybackModel.isUnplayableOffline`), reading reachability and
  /// audio presence at the moment of each start.
  @MainActor
  public static func startGate(
    reachability: @escaping @MainActor () -> ServerReachability,
    downloadStatus: DownloadStatusStore
  ) -> @MainActor (String, String?) -> Bool {
    { [weak downloadStatus] itemID, episodeID in
      guard let downloadStatus else { return false }
      return isUnplayable(
        reachability: reachability(),
        audioPresence: downloadStatus.audioPresence(for: itemID, episodeID: episodeID),
        hasResolvedPresence: downloadStatus.hasResolvedAudioPresence)
    }
  }
}
