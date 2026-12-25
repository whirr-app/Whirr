import AdSkip
import Foundation
import Persistence

/// Publishes status and identity changes to the streams handed out to the listener's screens.
extension EpisodeTranscriptCoordinator {
  func publish() {
    for (id, observer) in observers {
      let current = status(for: observer.identity)
      guard current != observer.last else { continue }
      observers[id]?.last = current
      observer.continuation.yield(current)
    }
    reportListenerGrantProgress()
  }

  func removeObserver(_ id: UInt64) {
    observers[id] = nil
  }

  func publishIdentities() {
    for (id, observer) in identityObservers {
      let current = eligibleIdentity(itemID: observer.itemID, episodeID: observer.episodeID)
      guard current != observer.last else { continue }
      identityObservers[id]?.last = current
      observer.continuation.yield(current)
    }
  }

  func removeIdentityObserver(_ id: UInt64) {
    identityObservers[id] = nil
  }

  func eligibleIdentity(itemID: String, episodeID: String) -> AdSkipEpisodeIdentity? {
    let matches = localEpisodes.keys.filter {
      $0.itemID == itemID && $0.episodeID == episodeID && isEligible($0)
    }
    return matches.count == 1 ? matches.first : nil
  }
}
