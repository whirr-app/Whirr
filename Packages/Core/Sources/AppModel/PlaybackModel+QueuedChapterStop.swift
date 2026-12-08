import Foundation
import Persistence
import PlayerCore

extension PlaybackModel {

  /// Follows the first live Up Next row. While it is a chapter of the loaded audiobook,
  /// PlayerCore stops at the end of whichever chapter is playing, and `driveSegmentAdvance` then
  /// starts that row as after any chapter stop. Without it a book started whole plays on into its
  /// next chapter, and a chapter queued from the player waits for the whole book to end.
  internal func observeUpNextFront(_ reading: any ListeningQueueReading) -> Task<Void, Never> {
    let rows = reading.observeQueue()
    return Task { [weak self] in
      for await queue in rows {
        guard Task.isCancelled == false, let self else { return }
        let front = queue.first { $0.isTombstone == false }
        guard front != self.upNextFront else { continue }
        self.upNextFront = front
        self.sendQueuedChapterStop()
      }
    }
  }

  /// Tells PlayerCore whether to stop at the end of the playing chapter, whenever the first row
  /// changes.
  internal func sendQueuedChapterStop() {
    guard isQuiescedForLogout == false, loadedItemID != nil else { return }
    player.send(.setChapterStop(stopsAtPlayingChapter))
  }

  /// After a load, which keeps the stop across a reload of the same title and turns it off for
  /// any other, only a stop that is on needs saying. Sent before play, so it is armed for the
  /// first second played.
  internal func sendQueuedChapterStopAfterLoad() {
    guard isQuiescedForLogout == false, stopsAtPlayingChapter else { return }
    player.send(.setChapterStop(true))
  }

  private var stopsAtPlayingChapter: Bool {
    guard let loadedItemID else { return false }
    return Self.stopsAtPlayingChapter(
      front: upNextFront, loadedItemID: loadedItemID, loadedEpisodeID: loadedEpisodeID)
  }

  private static func stopsAtPlayingChapter(
    front: ListeningQueueItem?, loadedItemID: String, loadedEpisodeID: String?
  ) -> Bool {
    guard let front, front.chapter != nil, loadedEpisodeID == nil else { return false }
    return front.identity.itemID == loadedItemID && front.identity.episodeID == nil
  }
}
