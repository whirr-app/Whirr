import Persistence

public struct SpotlightEpisodeDigester: SpotlightEpisodeDigesting {
  public init() {}

  public func episodeDigest(identityKey: String) -> String {
    PodcastCloudIdentity.episodeDigest(identityKey: identityKey)
  }
}
