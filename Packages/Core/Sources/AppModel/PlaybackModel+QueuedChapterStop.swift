import Foundation
import Persistence
import PlayerCore

extension PlaybackModel {

  /// Follows the first live Up Next row. While it is a chapter of the loaded audiobook,
  /// PlayerCore stops at the end of whichever chapter is playing, and `driveSegmentAdvance` then
  /// starts that row as after any chapter stop. Without it a book started whole plays on into its
  /// next chapter, and a chapter queued from the player waits for the whole book to end. An empty
  /// Up Next withdraws "Start Up Next when this chapter ends": there is nothing to start.
  internal func observeUpNextFront(_ reading: any ListeningQueueReading) -> Task<Void, Never> {
    let rows = reading.observeQueue()
    return Task { [weak self] in
      for await queue in rows {
        guard Task.isCancelled == false, let self else { return }
        let front = queue.first { $0.isTombstone == false }
        guard front != self.upNextFront else { continue }
        self.upNextFront = front
        if front == nil { self.upNextAfterChapter = false }
        self.sendQueuedChapterStop()
      }
    }
  }

  // MARK: - Start Up Next when this chapter ends

  /// The audiobook "Start Up Next when this chapter ends" is for: the loaded one or, before the
  /// first play after a launch, the one the player shows, which Play resumes. Its load then keeps
  /// the choice and arms the stop. Never an episode, whose chapters are never stopped at.
  public var chapterHandOffItemID: String? {
    if let loadedItemID { return loadedEpisodeID == nil ? loadedItemID : nil }
    guard let nowPlayingIdentity, nowPlayingIdentity.episodeID == nil else { return nil }
    return nowPlayingIdentity.itemID
  }

  /// The listener's "Start Up Next: When This Chapter Ends / When This Book Ends", only turned on
  /// while Up Next has a row to start: otherwise the stop would pause the book for nothing.
  public func setUpNextAfterChapter(_ isOn: Bool) {
    guard isQuiescedForLogout == false, chapterHandOffItemID != nil,
      upNextAfterChapter != isOn, isOn == false || upNextFront != nil
    else { return }
    upNextAfterChapter = isOn
    sendQueuedChapterStop()
  }

  /// At a chapter stop: the queued chapter is spent, and a chosen hand-off is taken once. Returns
  /// the book to send to the front of Up Next when the choice was on.
  internal func takeChapterHandOff() -> ListeningIdentity? {
    playingQueueChapter = nil
    guard upNextAfterChapter, let loadedItemID, loadedEpisodeID == nil else { return nil }
    withdrawUpNextAfterChapter()
    return ListeningIdentity.resolving(itemID: loadedItemID, episodeID: nil)
  }

  /// The sleep timer took the boundary: the chapter the choice meant has ended in silence, so a
  /// later Play continues the book whole.
  internal func withdrawUpNextAfterChapter() {
    guard upNextAfterChapter else { return }
    upNextAfterChapter = false
    sendQueuedChapterStop()
  }

  /// A load of another title. PlayerCore drops the stop itself, so nothing is sent. The guards
  /// spare observers a write that changes nothing.
  internal func forgetChapterHandOff() {
    if upNextAfterChapter { upNextAfterChapter = false }
    if playingQueueChapter != nil { playingQueueChapter = nil }
  }

  /// PlayerCore drops a queue row's stop once the playhead leaves the chapter, so the chapter is
  /// forgotten when a position outside it is applied, with PlayerCore's own slack at the start.
  internal func notePlayingQueueChapter(at position: Double) {
    guard let chapter = playingQueueChapter else { return }
    if position < chapter.start - PlayerReducer.segmentStartSlack || position >= chapter.end {
      playingQueueChapter = nil
    }
  }

  // MARK: - Sending the stop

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
    guard let loadedItemID, loadedEpisodeID == nil else { return false }
    return upNextAfterChapter
      || Self.frontStopsAtPlayingChapter(upNextFront, loadedItemID: loadedItemID)
  }

  /// A chapter of the loaded audiobook first in Up Next stops the playing chapter at its
  /// end. Public so the Up Next sheet's boundary row states the same rule PlayerCore is sent.
  nonisolated public static func frontStopsAtPlayingChapter(
    _ front: ListeningQueueItem?, loadedItemID: String
  ) -> Bool {
    guard let front, front.chapter != nil else { return false }
    return front.identity.itemID == loadedItemID && front.identity.episodeID == nil
  }
}
