import AppModel

/// The one rule every Play outside item detail follows: a book that is
/// not playing here starts through the listen offer; a podcast, a book already playing, or a
/// composition with no offer starts at once.
enum ListenOfferStarting {
  static func consults(
    _ starts: ListenOfferStarts?, itemID: String, episodeID: String?, playback: PlaybackModel
  ) -> ListenOfferStarts? {
    guard let starts, episodeID == nil, playback.isPlaybackIntended(for: itemID) == false else {
      return nil
    }
    return starts
  }

  static func start(
    _ starts: ListenOfferStarts?, itemID: String, episodeID: String?, playback: PlaybackModel,
    start: @escaping @MainActor () async -> Void
  ) {
    guard let starts = consults(starts, itemID: itemID, episodeID: episodeID, playback: playback)
    else {
      Task { await start() }
      return
    }
    starts.play(itemID: itemID, start: start)
  }

  /// As `start`, for a caller that needs to know whether the book started.
  static func startReporting(
    _ starts: ListenOfferStarts?, itemID: String, episodeID: String?, playback: PlaybackModel,
    start: @escaping @MainActor () async -> Bool
  ) async -> Bool {
    guard let starts = consults(starts, itemID: itemID, episodeID: episodeID, playback: playback)
    else { return await start() }
    return await starts.playReporting(itemID: itemID, start: start)
  }
}
