import Persistence
import SyncEngine

/// What a Downloading row's controls do.
public enum DownloadActivityControl: Sendable, Equatable {
  case pause
  case resume
  case cancel

  /// Cancelling from Downloads is a removal by hand, so the Up Next, Smart List and pinned-list
  /// decline wrappers record it and the next pass does not download the entry again.
  static let cancelSource = DownloadPurgeSource.storage
}

extension DownloadIntents {
  /// Routes a control to the spine the entry lives on: a book as a whole item (every medium, as
  /// the item page's control does), an episode on its own.
  public func perform(_ control: DownloadActivityControl, on entry: DownloadActivityEntry)
    async throws
  {
    if let episodeID = entry.episodeID {
      switch control {
      case .pause: try await pauseEpisodeDownload(itemID: entry.itemID, episodeID: episodeID)
      case .resume: try await resumeEpisodeDownload(itemID: entry.itemID, episodeID: episodeID)
      case .cancel:
        try await purgeEpisodeDownload(
          itemID: entry.itemID, episodeID: episodeID, source: DownloadActivityControl.cancelSource)
      }
    } else {
      switch control {
      case .pause: try await pauseItemDownload(itemID: entry.itemID)
      case .resume: try await resumeItemDownload(itemID: entry.itemID)
      case .cancel:
        try await purgeItemDownload(
          itemID: entry.itemID, source: DownloadActivityControl.cancelSource)
      }
    }
  }
}
