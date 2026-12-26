import Persistence

extension PlaybackModel {
  /// The audiobook "Start Up Next when this chapter ends" is for: the loaded one or, before the
  /// first play after a launch, the one the player shows, which Play resumes. Its load then keeps
  /// the choice and arms the stop. Never an episode, whose chapters are never stopped at.
  public var chapterHandOffItemID: String? {
    if let loadedItemID { return loadedEpisodeID == nil ? loadedItemID : nil }
    guard let nowPlayingIdentity, nowPlayingIdentity.episodeID == nil else { return nil }
    return nowPlayingIdentity.itemID
  }

  public func setUpNextAfterChapter(_ isOn: Bool) {
    guard !isQuiescedForLogout, chapterHandOffItemID != nil else { return }
    queue.setUpNextAfterChapter(isOn)
  }

  /// A chapter of the loaded audiobook first in Up Next stops the playing chapter at its
  /// end. Public so the Up Next sheet's boundary row states the same rule PlayerCore is sent.
  nonisolated public static func frontStopsAtPlayingChapter(
    _ front: ListeningQueueItem?, loadedItemID: String
  ) -> Bool {
    PlaybackQueueCoordinator.frontStopsAtPlayingChapter(front, loadedItemID: loadedItemID)
  }
}
