import AppModel

extension PlaybackModel {
  /// A show row's play pill. Pause and resume act on the loaded episode in place, as the swipe
  /// does; a start goes through the same `start` the swipe uses, from the beginning for a finished
  /// episode. A failed start reports itself through the player's start failure.
  func performPlayPillTap(
    _ tap: PodcastShowViewPresentation.PlayPillTap, itemID: String, episodeID: String
  ) async {
    switch tap {
    case .toggleLoaded(let pause):
      await performSwipePlayback(pause: pause, itemID: itemID, episodeID: episodeID)
    case .start(let fromStart):
      await start(itemID: itemID, episodeID: episodeID, fromStart: fromStart)
    }
  }
}
