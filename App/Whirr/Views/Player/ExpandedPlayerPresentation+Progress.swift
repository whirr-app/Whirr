import AppModel
import Persistence

extension ExpandedPlayerPresentation {

  /// The best whole-item duration before a live `PlayerItem` exists. Podcast episode screens must
  /// not use the parent show's item-detail duration, so only an item-level one is eligible there;
  /// the retained bookmark is the fallback for both media kinds.
  static func timelineDurationSeconds(
    itemID: String, episodeID: String? = nil, displayedItem: PlaybackBookmark?,
    itemDetailDurationSeconds: Double?
  ) -> Double? {
    if episodeID == nil, let itemDetailDurationSeconds, itemDetailDurationSeconds > 0 {
      return itemDetailDurationSeconds
    }
    guard
      let displayedItem,
      displayedItem.serverItemId == itemID,
      displayedItem.episodeID == episodeID
    else { return nil }
    return displayedItem.durationSeconds
  }

  /// The position the timeline draws. A finished retained item reads as played to its end: an
  /// episode marked finished keeps its saved position (`RSSEpisodeProgressBackend.markFinished`),
  /// so drawing that position would show a finished episode part-way through. A loaded item always
  /// shows its live playhead.
  static func timelinePositionSeconds(
    itemID: String, episodeID: String?, savedPosition: Double, displayedItem: PlaybackBookmark?,
    isLoaded: Bool, totalDuration: Double?
  ) -> Double {
    guard isLoaded == false,
      let displayedItem, displayedItem.isFinished,
      displayedItem.serverItemId == itemID, displayedItem.episodeID == episodeID,
      let totalDuration, totalDuration > 0
    else { return savedPosition }
    return totalDuration
  }

  /// The duration "Mark as Finished" records as the completed position. For an episode the
  /// item-detail fetch describes the show, which would stamp a whole podcast's length on one
  /// episode, so prefer the live timeline (`livePlayerItem` confirms it is this episode's), then a
  /// bookmark for the same `(item, episode)` pair; a sibling's gives `nil`. For an item: the
  /// detail fetch, then the retained projection if it names the same item.
  static func finishDurationSeconds(
    itemID: String, episodeID: String?, displayedItem: PlaybackBookmark?,
    itemDetailDurationSeconds: Double?, liveTotalDuration: Double?
  ) -> Double? {
    guard let episodeID else {
      if let itemDetailDurationSeconds { return itemDetailDurationSeconds }
      guard let displayedItem, displayedItem.serverItemId == itemID, displayedItem.episodeID == nil
      else { return nil }
      return displayedItem.durationSeconds
    }
    if let liveTotalDuration, liveTotalDuration > 0 { return liveTotalDuration }
    guard
      let displayedItem,
      displayedItem.serverItemId == itemID,
      displayedItem.episodeID == episodeID
    else { return nil }
    return displayedItem.durationSeconds
  }

  /// The progress state for the overflow menu, only when the retained bookmark belongs to the
  /// exact item or episode displayed by this player. A sibling episode must never lend its state.
  static func playbackStatus(
    itemID: String, episodeID: String?, displayedItem: PlaybackBookmark?,
    retainedPositionSeconds: Double
  ) -> ItemPlaybackStatus? {
    guard
      let displayedItem,
      displayedItem.serverItemId == itemID,
      displayedItem.episodeID == episodeID
    else { return nil }
    return MediaProgressActionPolicy.playbackStatus(
      progressSeconds: retainedPositionSeconds,
      isFinished: displayedItem.isFinished)
  }
}
