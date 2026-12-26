import Foundation
import Persistence
import PlayerCore
import SyncEngine

/// Promotion is a swap-and-seek onto an already-downloaded local file, not a gapless handover.
/// The short interruption is the accepted cost of promoting immediately; a podcast episode has no
/// track boundary to wait for.
extension PlaybackModel {

  private func ownsPromotion(
    itemID: String, episodeID: String?, generation: Int
  ) -> Bool {
    isQuiescedForLogout == false
      && generation == playbackGeneration
      && loadedPlaybackGeneration == generation
      && activeItemID == itemID
      && loadedItemID == itemID
      && activeEpisodeID == episodeID
      && loadedEpisodeID == episodeID
      && isStreamingSource
      && promotedGeneration != playbackGeneration
  }

  /// Whether the swap may happen now. A seek or a track boundary only puts it off: it is tried
  /// again when the phase settles.
  private func isReadyToPromote(_ context: LoadedPlaybackContext) -> Bool {
    guard !Task.isCancelled,
      ownsPromotion(itemID: context.itemID, episodeID: context.episodeID, generation: context.generation)
    else { return false }
    return promotion.canPromote(
      in: phase,
      retry: { [weak self] in await self?.handleCompletedDownload(context) })
  }

  internal func handleCompletedDownload(_ context: LoadedPlaybackContext) async {
    guard isReadyToPromote(context) else { return }
    await enqueuePromotion(context)
  }

  /// Promotions share the same operation tail as starts, so a download completion cannot enter
  /// SyncEngine between a start's preparation and its cleanup.
  private func enqueuePromotion(_ context: LoadedPlaybackContext) async {
    let previousOperation = startOperationTail
    let operation = Task { [weak self] in
      await previousOperation?.value
      guard let self else { return }
      await self.performPromotion(context)
    }
    startOperationTail = operation
    await withTaskCancellationHandler {
      await operation.value
    } onCancel: {
      operation.cancel()
    }
  }

  private func performPromotion(_ context: LoadedPlaybackContext) async {
    guard isReadyToPromote(context) else { return }

    guard let prepared = await localCopy(for: context), isReadyToPromote(context) else { return }
    guard prepared.source == .local,
      let item = try? Self.makePlayerItem(itemID: context.itemID, prepared: prepared)
    else { return }

    // A promoted episode is a single local file, so it can be trimmed from here on.
    let pendingTrim = await enhancements.prepareTrimBeforeLoad(for: prepared)
    guard isReadyToPromote(context) else {
      pendingTrim?.task.cancel()
      return
    }
    swapToLocalCopy(prepared, item: item, context: context, pendingTrim: pendingTrim)
  }

  /// The prepared local session, kept from an earlier attempt or asked for now. The coordinator has
  /// already switched the durable session to local when it returns one, so losing only the PlayerCore
  /// swap is safe: the next start for this identity picks up the local session.
  private func localCopy(for context: LoadedPlaybackContext) async -> PreparedPlayback? {
    if let kept = promotion.preparedCopy { return kept }
    let prepared = await sync.promoteStreamingSessionToLocalDownload(
      itemID: context.itemID, episodeID: context.episodeID,
      currentPosition: player.state.globalPosition,
      streamedDuration: player.state.item?.timeline.totalDuration)
    guard
      ownsPromotion(itemID: context.itemID, episodeID: context.episodeID, generation: context.generation)
    else { return nil }
    promotion.preparedCopy = prepared
    return prepared
  }

  private func swapToLocalCopy(
    _ prepared: PreparedPlayback, item: PlayerItem, context: LoadedPlaybackContext,
    pendingTrim: PendingPlaybackTrim?
  ) {
    var item = item
    item.podcastCuts = player.state.item?.podcastCuts.resuming ?? PodcastCuts()
    // The stall deadline clears intent, not the listener.
    let wasPlaybackIntended =
      player.isPlaybackIntended || (phase == .stalled && promotion.recoversFromStall)
    let livePosition = player.state.globalPosition
    let resolvedRate = rateCoordinator?.effectiveRate(forItemID: context.itemID) ?? player.state.rate
    playbackGeneration += 1
    let newGeneration = playbackGeneration
    player.send(
      .load(
        item: item, initialGlobalPosition: livePosition, rate: resolvedRate,
        trim: pendingTrim?.ready?.map))
    setLoaded(
      itemID: context.itemID, episodeID: context.episodeID, isStreaming: false, generation: newGeneration)
    enhancements.loadSkipRanges(for: prepared, generation: newGeneration)
    loadLookBack(for: prepared)
    enhancements.adoptTrim(pendingTrim, generation: newGeneration)
    completedGeneration = nil
    eventBridge?.resetForwardingState()
    promotedGeneration = newGeneration
    if wasPlaybackIntended { player.send(.play) }
  }
}
