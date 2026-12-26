import CoreSupport
import Persistence

extension PlaybackQueueCoordinator {
  /// Which of a finished title's Up Next rows go before the next continuation is peeked.
  internal enum FinishedRowClearing: Sendable {
    /// The title played to its end: its whole-book or episode row, as a start consumes it.
    case wholeBookRow
    /// The listener marked the title finished: every row, its queued chapters too.
    case everyRow
  }

  enum Decision {
    case list(SmartListCandidate)
    case row(ListeningQueueItem)
    case failure(PlaybackStartFailure.Origin)
    case finish
  }

  /// Clear the finished row before peeking. An active Smart List takes precedence
  /// over Up Next (ADR 0016). Only an exhausted or absent run falls through.
  func decide(
    after finished: ListeningIdentity, clearing: FinishedRowClearing,
    using sources: Sources, isCurrent: @MainActor () -> Bool
  ) async -> Decision {
    guard isCurrent() else { return .finish }
    do {
      switch clearing {
      case .wholeBookRow: try await sources.store.acknowledgeStarted(identity: finished, rowID: nil)
      case .everyRow: try await sources.store.remove(identity: finished)
      }
    } catch {
      return .failure(.queueAdvance)
    }
    guard isCurrent() else { return .finish }

    if let run = await sources.continuation.currentRun() {
      guard isCurrent() else { return .finish }
      let candidates: [SmartListCandidate]
      do {
        candidates = try await sources.continuation.nextEpisodes(
          after: run, excluding: finished, count: Self.offlineAdvanceLookahead)
      } catch {
        return .failure(.listAdvance)
      }
      guard isCurrent() else { return .finish }
      if let next = firstPlayableOffline(candidates, identity: { ($0.itemID, $0.episodeID) }) {
        return .list(next)
      }
      await sources.continuation.endRun(reason: .listExhausted)
    }
    guard isCurrent(), let next = await nextPlayableQueueRow() else { return .finish }
    return .row(next)
  }
}
