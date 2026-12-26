import Persistence

/// Queue changes for a resolved voice selection. Unlike the screen's item actions these do
/// not publish feedback to an unrelated view. A duplicate append keeps its distinct result.
@MainActor
public final class VoiceQueueActions {
  private let listeningQueue: any ListeningQueueStoring
  private let episodeIntents: any PodcastEpisodeIntents

  public init(listeningQueue: any ListeningQueueStoring, episodeIntents: any PodcastEpisodeIntents) {
    self.listeningQueue = listeningQueue
    self.episodeIntents = episodeIntents
  }

  public func playNext(itemID: String, episodeID: String?) async throws -> ListeningQueueAppendOutcome {
    if let episodeID {
      try await episodeIntents.playNext(itemID: itemID, episodeID: episodeID)
    } else {
      try await listeningQueue.insertNext(identity: book(itemID))
    }
    // Inserting next moves an existing row to the front, so it always changes the queue.
    return .appended
  }

  public func addToUpNext(itemID: String, episodeID: String?) async throws -> ListeningQueueAppendOutcome {
    if let episodeID {
      return try await episodeIntents.addToUpNext(itemID: itemID, episodeID: episodeID)
    }
    return try await listeningQueue.append(identity: book(itemID))
  }

  private func book(_ itemID: String) throws -> ListeningIdentity {
    guard PodcastSourceIdentity.abs(itemId: itemID) != nil,
      let identity = ListeningIdentity.audiobook(itemID: itemID)
    else { throw ListeningQueueStoreError.episodeIdentityRequired }
    return identity
  }
}
