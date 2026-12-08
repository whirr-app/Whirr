import Persistence
import PlayerCore

extension ExpandedPlayerPresentation {

  /// Whether transport (play/pause/skip) and the scrubber should act at all. True for a live
  /// session and for a retained-but-not-yet-active item, since `PlaybackModel.play(itemID:)`,
  /// `skip(itemID:by:)` and `startOrSeek(itemID:toGlobalOffset:)` prepare a session on demand.
  static func isTransportEnabled(
    itemID: String, episodeID: String? = nil, activeItemID: String?,
    activeEpisodeID: String? = nil, loadedItemID: String?, loadedEpisodeID: String? = nil,
    displayedItem: PlaybackBookmark?
  ) -> Bool {
    if activeItemID == itemID, activeEpisodeID == episodeID {
      return loadedItemID == itemID && loadedEpisodeID == episodeID
    }
    return activeItemID == nil && displayedItem?.serverItemId == itemID
      && displayedItem?.episodeID == episodeID
  }

  /// Returns PlayerCore's item only when both identity sources agree it belongs to this screen.
  /// This keeps a previous item's duration and chapters out of a newly requested item's timeline
  /// while preparation is suspended.
  static func livePlayerItem(
    itemID: String, episodeID: String? = nil, loadedItemID: String?,
    loadedEpisodeID: String? = nil, playerItem: PlayerItem?
  ) -> PlayerItem? {
    guard
      loadedItemID == itemID,
      loadedEpisodeID == episodeID,
      playerItem?.id == itemID,
      playerItem?.episodeID == episodeID
    else { return nil }
    return playerItem
  }

  /// Returns PlayerCore's low-frequency item projection only when both identity sources agree it
  /// belongs to this screen. Like `livePlayerItem` but without the position, so it does not
  /// invalidate readers on every engine tick.
  static func liveQuickActionsItem(
    itemID: String, episodeID: String? = nil, loadedItemID: String?,
    loadedEpisodeID: String? = nil, quickActionsItem: PlayerQuickActionsItem?
  ) -> PlayerQuickActionsItem? {
    guard
      loadedItemID == itemID,
      loadedEpisodeID == episodeID,
      quickActionsItem?.id == itemID,
      quickActionsItem?.episodeID == episodeID
    else { return nil }
    return quickActionsItem
  }
}
