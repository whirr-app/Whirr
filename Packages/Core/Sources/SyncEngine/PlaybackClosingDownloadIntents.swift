import Persistence

/// The titles a hand removal takes the downloaded audio of.
public enum DownloadRemoval: Sendable, Equatable {
  /// A book, or every episode of a show.
  case item(String)
  case episode(itemID: String, episodeID: String)
  /// Episodes their shows no longer list.
  case episodes(Set<ListeningIdentity>)
  case everything

  public func includes(itemID: String, episodeID: String?) -> Bool {
    switch self {
    case .item(let removed): removed == itemID
    case .episode(let removed, let removedEpisode): removed == itemID && removedEpisode == episodeID
    case .episodes(let removed):
      ListeningIdentity.resolving(itemID: itemID, episodeID: episodeID).map(removed.contains) ?? false
    case .everything: true
    }
  }
}

/// Wraps the listener's download intents so removing a download by hand first closes the title
/// playing from it. The close returns before the removal starts, so no file goes while the player
/// holds it. Automatic removals and ebook removals never close playback.
public struct PlaybackClosingDownloadIntents: DownloadIntentsDecorator, Sendable {
  /// Read by the App's composition tests, which check the coordinator behind the wrappers.
  public let wrapped: any DownloadIntents
  private let removedEpisodes: @Sendable () async throws -> Set<ListeningIdentity>
  private let closePlayback: @Sendable (DownloadRemoval) async -> Void

  /// - Parameter removedEpisodes: the downloaded episodes `purgeTombstonedEpisodeDownloads` takes.
  public init(
    wrapping wrapped: any DownloadIntents,
    removedEpisodes: @escaping @Sendable () async throws -> Set<ListeningIdentity>,
    closePlayback: @escaping @Sendable (DownloadRemoval) async -> Void
  ) {
    self.wrapped = wrapped
    self.removedEpisodes = removedEpisodes
    self.closePlayback = closePlayback
  }

  public func purgeEpisodeDownload(
    itemID: String, episodeID: String, source: DownloadPurgeSource
  ) async throws {
    if source.isHandRemoval { await closePlayback(.episode(itemID: itemID, episodeID: episodeID)) }
    try await wrapped.purgeEpisodeDownload(itemID: itemID, episodeID: episodeID, source: source)
  }

  /// Cancelling from Downloads takes only an unfinished book, which cannot be what is playing.
  public func purgeItemDownload(itemID: String, source: DownloadPurgeSource) async throws {
    if source.isHandRemoval, source != .activityCancel { await closePlayback(.item(itemID)) }
    try await wrapped.purgeItemDownload(itemID: itemID, source: source)
  }

  public func purgeItemAudioDownload(itemID: String, source: DownloadPurgeSource) async throws {
    if source.isHandRemoval { await closePlayback(.item(itemID)) }
    try await wrapped.purgeItemAudioDownload(itemID: itemID, source: source)
  }

  public func purgeAllDownloads(source: DownloadPurgeSource) async throws {
    if source.isHandRemoval { await closePlayback(.everything) }
    try await wrapped.purgeAllDownloads(source: source)
  }

  public func purgeTombstonedEpisodeDownloads(source: DownloadPurgeSource) async throws {
    if source.isHandRemoval { await closePlayback(.episodes(try await removedEpisodes())) }
    try await wrapped.purgeTombstonedEpisodeDownloads(source: source)
  }
}
