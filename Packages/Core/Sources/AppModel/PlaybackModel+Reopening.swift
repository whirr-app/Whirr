import PlayerCore

extension PlaybackModel {
  /// Keeps a move made while the loaded title is being opened again, usually after its stream
  /// stalled, and replays it once the title is ready. The player still holds the dead stream then and
  /// refuses to move, for as long as the server takes to answer. Every surface that moves the playhead
  /// asks this first. `true` means the move was taken; `false` leaves the caller to send the intent.
  ///
  /// The move is kept as it was made, not as a place: another device may have listened further, and the
  /// title then opens at a place this phone does not know yet. `canFinish` is false for a skip that must
  /// stop at the title's end instead of finishing it.
  @discardableResult
  public func keepMoveWhileReopening(_ intent: PlayerIntent, canFinish: Bool = true) -> Bool {
    guard phase == .preparing, loadedPlaybackGeneration != playbackGeneration,
      let itemID = loadedItemID, isLoaded(itemID: itemID, episodeID: loadedEpisodeID),
      let item = player.state.item, let target = Self.target(of: intent, from: currentTime, in: item)
    else { return false }
    let earlier = movesWhileReopening.flatMap { $0.generation == playbackGeneration ? $0.moves : nil } ?? []
    movesWhileReopening = (generation: playbackGeneration, moves: earlier + [(intent, canFinish)])
    presentation.setCurrentTime(min(max(target, 0), item.timeline.totalDuration), phase: phase)
    return true
  }

  /// Hands the kept moves to a second start of the title still being opened, such as Play pressed
  /// again on a slow connection. Call it before the start takes its new generation.
  internal func carryMovesToNextStart(itemID: String, episodeID: String?) {
    guard phase == .preparing, isLoaded(itemID: itemID, episodeID: episodeID),
      movesWhileReopening?.generation == playbackGeneration
    else { return }
    movesWhileReopening?.generation += 1
  }

  /// Sends the kept moves to the title just loaded, so the player's own rules for a chapter stop and
  /// for the end of the title apply to them.
  internal func replayMovesWhileReopening(generation: Int) {
    guard let kept = movesWhileReopening else { return }
    movesWhileReopening = nil
    guard kept.generation == generation, ownsGeneration(generation) else { return }
    for move in kept.moves {
      if case .skip(let delta) = move.intent, !move.canFinish {
        player.send(.seek(toGlobalOffset: max(0, player.state.globalPosition + delta)))
      } else {
        player.send(move.intent)
      }
    }
  }

  /// Where a move would go from `place`, or nil for an intent that is not one.
  private static func target(of intent: PlayerIntent, from place: Double, in item: PlayerItem) -> Double? {
    let target: Double? =
      switch intent {
      case .seek(let offset): offset
      case .selectChapter(let chapter): chapter.start
      case .skip(let delta): place + delta
      case .nextChapter: chapterNavigationTarget(in: item.chapters, position: place, forward: true)?.start
      case .previousChapter: chapterNavigationTarget(in: item.chapters, position: place, forward: false)?.start
      default: nil
      }
    return target.flatMap { $0.isFinite ? $0 : nil }
  }
}
