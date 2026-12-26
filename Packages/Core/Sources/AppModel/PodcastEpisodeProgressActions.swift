import CoreSupport
import Persistence

/// Coordinates an item action's progress write with the live playback session.
///
/// Every swipe, menu and multi-select finish stops the title under the playhead first, so a batch
/// can capture one generation and prepare one continuation after its loop. An episode's trim and
/// reset seek belong to `PodcastEpisodeIntents`, which every episode write passes through; this
/// owns them only for a book.
@MainActor
public struct PodcastEpisodeProgressActions {
  private static let log = CoreLogging.logger(category: "ItemProgressActions")

  private let actions: ItemActionsModel
  private let playback: PlaybackModel

  public init(actions: ItemActionsModel, playback: PlaybackModel) {
    self.actions = actions
    self.playback = playback
  }

  /// Stops first so a progress tick from the live session cannot overwrite the completed state.
  /// When the finished title was the one playing, the next continuation is then prepared paused:
  /// playback does not resume, but the player keeps its next row instead of the finished title.
  @discardableResult
  public func markAsFinished(
    itemID: String, episodeID: String?, duration: Double?
  ) async -> ItemActionResult {
    let finished = await finish(itemID: itemID, episodeID: episodeID, duration: duration)
    if let identity = finished.identity, let generation = finished.stoppedGeneration {
      await playback.prepareContinuationPaused(
        after: identity, clearing: .everyRow, generation: generation)
    }
    return finished.result
  }

  /// One target's finish, without the continuation step.
  ///
  /// A multi-select batch runs this for every target and prepares one continuation after the loop:
  /// preparing per target could start a row a later target in the same batch is about to finish.
  @discardableResult
  func finish(
    itemID: String, episodeID: String?, duration: Double?
  ) async -> FinishedTarget {
    let identity = ListeningIdentity.resolving(itemID: itemID, episodeID: episodeID)
    var generation: Int?
    // The stop stays here even for an episode, whose intents also stop an active one: a batch
    // needs this generation, and after it the intents see nothing active and only write and trim.
    if isActive(itemID: itemID, episodeID: episodeID) {
      await playback.stop()
      generation = playback.playbackGeneration
    }
    let result = await actions.markAsFinished(
      itemID: itemID, episodeID: episodeID, duration: duration)
    guard result == .succeeded else {
      return FinishedTarget(result: result, identity: nil, stoppedGeneration: nil)
    }
    return FinishedTarget(result: result, identity: identity, stoppedGeneration: generation)
  }

  /// The single continuation step a batch runs once every target has finished.
  ///
  /// `alsoFinished` are the identities it finished: their Up Next rows go before the preparation
  /// peeks, so a row the listener just marked finished cannot be started as the next thing to play.
  func prepareContinuation(
    after finished: ListeningIdentity, generation: Int, alsoFinished: [ListeningIdentity]
  ) async {
    for identity in alsoFinished where identity != finished {
      do {
        try await playback.queue.remove(identity: identity)
      } catch {
        // Without the removal the peek could select a title this batch finished. Nothing is
        // presented before the start, so there is no surface to report it on; log and leave it.
        Self.log.error(
          "A batch-finish continuation could not clear a finished title's row: \(String(describing: type(of: error)), privacy: .public)"
        )
        return
      }
    }
    await playback.prepareContinuationPaused(
      after: finished, clearing: .everyRow, generation: generation)
  }

  /// Persists first, then moves the live playhead so the screen and player agree on the reset. An
  /// episode's intents seek for it.
  @discardableResult
  public func resetProgress(
    itemID: String, episodeID: String?, category: ItemMediaCategory = .audiobook
  ) async -> ItemActionResult {
    let result = await actions.resetProgress(
      itemID: itemID, episodeID: episodeID, category: category)
    if result == .succeeded, episodeID == nil, isActive(itemID: itemID, episodeID: nil) {
      playback.seek(itemID: itemID, toGlobalOffset: 0)
    }
    return result
  }

  private func isActive(itemID: String, episodeID: String?) -> Bool {
    playback.activeItemID == itemID && playback.activeEpisodeID == episodeID
  }

  struct FinishedTarget {
    let result: ItemActionResult
    /// The identity the write finished, `nil` when the write failed.
    let identity: ListeningIdentity?
    /// The generation captured right after this finish stopped the active title. Non-nil only when
    /// the write landed and the title was the one playing.
    let stoppedGeneration: Int?
  }
}
