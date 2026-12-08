import Persistence

/// The download coordinator as one automatic requester sees it: every row it creates is stamped
/// with that requester's `DownloadRequestSource`, so the Downloads screen can say why it
/// downloaded. The coordinator itself conforms to none of the requester protocols, so wiring a
/// requester without naming its source does not compile.
public struct SourcedDownloadRequests: Sendable {
  public let source: DownloadRequestSource
  private let coordinator: DownloadCoordinator

  init(source: DownloadRequestSource, coordinator: DownloadCoordinator) {
    self.source = source
    self.coordinator = coordinator
  }

  public func requestDownload(itemID: String) async throws {
    try await coordinator.planAudioDownload(itemID: itemID, source: source)
  }

  public func requestEbookDownload(itemID: String) async throws {
    try await coordinator.planEbookDownload(itemID: itemID, source: source)
  }

  public func requestEpisodeDownload(itemID: String, episodeID: String) async throws {
    try await coordinator.planEpisodeDownload(itemID: itemID, episodeID: episodeID, source: source)
  }

  public func purgeItemAudioDownload(itemID: String, source: DownloadPurgeSource) async throws {
    try await coordinator.purgeItemAudioDownload(itemID: itemID, source: source)
  }

  public func purgeEpisodeDownload(
    itemID: String, episodeID: String, source: DownloadPurgeSource
  ) async throws {
    try await coordinator.purgeEpisodeDownload(itemID: itemID, episodeID: episodeID, source: source)
  }

  public func isQueuePausedForLowDisk() async -> Bool {
    await coordinator.isQueuePausedForLowDisk()
  }
}

extension SourcedDownloadRequests: QueueAutoDownloadRequesting, SavedShelfAutoDownloadRequesting,
  PinnedListDownloadRequesting, SmartListDownloadRequesting, SeriesSuccessorDownloadRequesting
{}

extension DownloadCoordinator {
  /// This coordinator's requests on behalf of `source`.
  public nonisolated func requests(from source: DownloadRequestSource) -> SourcedDownloadRequests {
    SourcedDownloadRequests(source: source, coordinator: self)
  }
}
