import Foundation
import Persistence

extension PlaybackModel {

  /// Refuses a start that cannot succeed because the device has no network and the title's audio
  /// is not on disk. Without it such a start closes the current local session, waits out the
  /// `/play` timeout and fails, leaving the old audio running with nothing recording it.
  ///
  /// Runs before `start` changes anything, so a refused requested start leaves the current title
  /// playing and recording. An automatic start (queue or list advance) takes the same
  /// `.recoverableError` state its other failures use, so the player keeps a Retry. `true` means
  /// the start was refused.
  internal func refuseStartIfUnplayableOffline(
    itemID: String, episodeID: String?, origin: PlaybackStartFailure.Origin,
    forceFreshSession: Bool
  ) -> Bool {
    guard let isUnplayableOffline else { return false }
    // The in-place resume branch of `start` touches no network, so it is never refused.
    let resumesInPlace =
      activeItemID == itemID && activeEpisodeID == episodeID && Self.isResumable(phase)
      && forceFreshSession == false
      && nextPlayStartsFresh(itemID: itemID, episodeID: episodeID) == false
    guard resumesInPlace == false, isUnplayableOffline(itemID, episodeID) else { return false }

    if origin.isAutomatic {
      // A failed automatic start normally leaves its title active (`resetStartIfOwned`), which is
      // what puts it, its reason and Retry in the player. Never retarget away from a loaded title.
      if loadedItemID == nil { setActive(itemID: itemID, episodeID: episodeID) }
      setAutomaticStartFailure(
        itemID: itemID, episodeID: episodeID, origin: origin,
        message: PlaybackCopy.unplayableOffline)
    } else {
      setStartFailure(PlaybackStartFailure(message: PlaybackCopy.unplayableOffline, origin: origin))
    }
    return true
  }

  /// How far an automatic advance looks for a title it can play.
  static let offlineAdvanceLookahead = 20

  /// The first of an advance's candidates that isn't refused offline. With none, the first, which
  /// the gate then refuses with Retry, as a single candidate always was.
  internal func firstPlayableOffline<Candidate>(
    _ candidates: [Candidate], identity: (Candidate) -> (itemID: String, episodeID: String?)
  ) -> Candidate? {
    guard let isUnplayableOffline else { return candidates.first }
    return candidates.first {
      let id = identity($0)
      return isUnplayableOffline(id.itemID, id.episodeID) == false
    } ?? candidates.first
  }

  /// The Up Next row an automatic advance starts: the first live row that can play.
  internal func nextPlayableQueueRow() async -> ListeningQueueItem? {
    let rows = await listeningQueue.peekLiveRows(limit: Self.offlineAdvanceLookahead)
    return firstPlayableOffline(rows) { ($0.identity.itemID, $0.identity.episodeID) }
  }
}
