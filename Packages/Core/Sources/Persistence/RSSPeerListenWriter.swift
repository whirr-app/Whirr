import Foundation

/// Applies the Watch's listens to this phone's rows, remembering which row each one wrote.
///
/// The peer-listen rule breaks a clock tie by the further position, because two devices' clocks
/// cannot say which listen came last. A row the Watch's own earlier listen wrote is no second
/// device: without this memory, skipping back on the Watch within a minute of its last report would
/// be refused here and then undone on the Watch. Every other writer moves the row's
/// `localSequence` on, so the tie rule returns as soon as anything else touches the episode.
///
/// In memory only: a relaunch falls back to the tie rule. One instance serves every route a Watch
/// listen arrives by.
public actor RSSPeerListenWriter {
  private struct Written {
    let localSequence: Int64
    let listenedAt: Date
  }

  private let store: RSSEpisodeStateStore
  private var written: [Int64: Written] = [:]

  public init(store: RSSEpisodeStateStore) {
    self.store = store
  }

  public func apply(
    episodeId: Int64, position: Double, finished: Bool, listenedAt: Date, duration: Double?, now: Date
  ) async throws -> RSSPeerListenOutcome {
    // An older listen delivered late is not the Watch's latest word, so it gets no exception.
    let previous = written[episodeId].flatMap { $0.listenedAt < listenedAt ? $0 : nil }
    let outcome = try await store.applyPeerListen(
      episodeId: episodeId, position: position, finished: finished, listenedAt: listenedAt,
      duration: duration, now: now, replacing: previous?.localSequence)
    if case .applied(let localSequence) = outcome {
      written[episodeId] = Written(localSequence: localSequence, listenedAt: listenedAt)
    }
    return outcome
  }
}
