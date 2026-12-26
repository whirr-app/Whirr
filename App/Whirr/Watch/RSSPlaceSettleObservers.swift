import AppModel

/// An RSS episode's place has settled on the phone: cloud sync sends it to the listener's other
/// devices, and the Watch is sent it if the episode is there.
nonisolated struct RSSPlaceSettleObservers: PodcastPlaybackSettleObserving {
  let cloud: (any PodcastPlaybackSettleObserving)?
  let watch: @Sendable (Set<Int64>) -> Void

  func playbackPositionSettled(episodeId: Int64?) {
    cloud?.playbackPositionSettled(episodeId: episodeId)
    if let episodeId { watch([episodeId]) }
  }
}
