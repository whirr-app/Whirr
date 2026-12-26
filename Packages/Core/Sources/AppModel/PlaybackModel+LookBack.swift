import Foundation
import SyncEngine

/// The loaded book as Look Back sees it: its downloaded files or its session stream resources, on
/// the book's clock, and its chapters.
public struct LookBackSource: Sendable, Equatable {
  public struct Chapter: Sendable, Equatable {
    public let start: Double
    public let title: String

    public init(start: Double, title: String) {
      self.start = start
      self.title = title
    }
  }

  public let itemID: String
  public let tracks: [LookBackTrack]
  public let chapters: [Chapter]

  public init(itemID: String, tracks: [LookBackTrack], chapters: [Chapter]) {
    self.itemID = itemID
    self.tracks = tracks
    self.chapters = chapters
  }
}

extension PlaybackModel {
  /// Records the book's audio for Look Back. Called at both load sites, a fresh load and a
  /// streaming-to-local promotion, after `setLoaded` has cleared the previous one: a book
  /// downloaded mid-play becomes local only through promotion, which replaces its streamed source.
  internal func loadLookBack(for prepared: PreparedPlayback) {
    guard prepared.episodeID == nil, prepared.tracks.isEmpty == false else { return }
    let chapters = prepared.chapters.map { LookBackSource.Chapter(start: $0.start, title: $0.title ?? "") }
    switch prepared.source {
    case .local:
      guard prepared.tracks.allSatisfy({ $0.url.isFileURL }) else { return }
      loadedLookBack = LookBackSource(
        itemID: prepared.itemID,
        tracks: prepared.tracks.map {
          LookBackTrack(audio: .file($0.url), startOffset: $0.startOffset, duration: $0.duration)
        },
        chapters: chapters)
    case .streaming:
      // The scheme itself: a stream resource is only ever fetched over HTTP(S).
      guard prepared.tracks.allSatisfy({ ["http", "https"].contains($0.url.scheme?.lowercased()) })
      else { return }
      loadedStreamedLookBack = LookBackSource(
        itemID: prepared.itemID,
        tracks: prepared.tracks.map {
          LookBackTrack(
            audio: .stream($0.url, mimeType: $0.mimeType, duration: $0.duration),
            startOffset: $0.startOffset, duration: $0.duration)
        },
        chapters: chapters)
    }
  }

  /// What Look Back reads for `itemID`: the downloaded files when the loaded book has them,
  /// otherwise its session stream. Nil when `itemID` is not the loaded book.
  public func lookBackSource(for itemID: String) -> LookBackSource? {
    if let local = loadedLookBack, local.itemID == itemID { return local }
    if let streamed = loadedStreamedLookBack, streamed.itemID == itemID { return streamed }
    return nil
  }

  /// Whether `itemID` is the unfinished audiobook a cold launch restored, shown but not yet loaded.
  /// Look Back is offered for it, and `loadForLookBack` loads it on demand. A finished bookmark is
  /// retained for its metadata but is not shown anywhere, so it is not a restored book.
  public func isRestoredAudiobook(itemID: String) -> Bool {
    guard activeItemID == nil, let bookmark = displayedItem, bookmark.isFinished == false
    else { return false }
    return bookmark.serverItemId == itemID && bookmark.episodeID == nil
  }

  /// Loads `itemID` paused so Look Back has its files and playhead, as a chapter skip on a cold
  /// launch does: the restored book is shown, but nothing is loaded until playback is asked for.
  /// True when `itemID` is the loaded book afterwards; a failed start leaves its own message.
  public func loadForLookBack(itemID: String) async -> Bool {
    await loadRestoredAudiobook(itemID: itemID)
  }

  /// Loads a cold launch's restored book paused, for an action that needs the engine's playhead
  /// and chapter map before the first Play (Look Back, an End of Chapter sleep timer). True when
  /// `itemID` is the loaded book afterwards; any other item is refused and left as it is.
  public func loadRestoredAudiobook(itemID: String) async -> Bool {
    if isLoaded(itemID: itemID, episodeID: nil) { return true }
    guard isRestoredAudiobook(itemID: itemID) else { return false }
    await start(
      itemID: itemID, episodeID: nil, fromStart: false, origin: .requested,
      forceFreshSession: false, expectedGeneration: playbackGeneration, playAfterStart: false)
    return isLoaded(itemID: itemID, episodeID: nil)
  }

  /// Loads any downloaded audiobook paused at its saved position, for Listen from here, which
  /// needs the book's files to probe before it plays: the loaded
  /// book is kept, a restored one loads as for Look Back, and anything else replaces what was
  /// loaded, as tapping Play on it would. True when `itemID` is the loaded book with its
  /// files afterwards; a streamed book has none, and a failed start leaves its own message.
  public func loadPausedForPickUp(itemID: String) async -> Bool {
    if isLoaded(itemID: itemID, episodeID: nil) == false {
      if isRestoredAudiobook(itemID: itemID) {
        _ = await loadRestoredAudiobook(itemID: itemID)
      } else {
        await start(
          itemID: itemID, episodeID: nil, fromStart: false, origin: .requested,
          forceFreshSession: false, expectedGeneration: playbackGeneration, playAfterStart: false)
      }
    }
    return isLoaded(itemID: itemID, episodeID: nil) && loadedLookBack?.itemID == itemID
  }

  /// Pauses the loaded item; does nothing when playback is not intended. `togglePlayPause()` is
  /// wrong for this: it would start a paused book.
  public func pause() {
    guard player.isPlaybackIntended else { return }
    player.send(.pause)
  }

  /// Pauses and returns the playhead, in book time, for a Look Back opening now. Views
  /// read no playhead themselves, so the sheet's host takes it from here.
  public func pauseForLookBack() -> Double {
    pause()
    return currentTime
  }

  /// Seeks the loaded item to `offset` and plays from there.
  public func play(fromGlobalOffset offset: Double) {
    if keepMoveWhileReopening(.seek(toGlobalOffset: offset)) { return }
    let isWhereItWas = abs(offset - currentTime) < 1
    player.send(.seek(toGlobalOffset: offset))
    guard player.isPlaybackIntended == false else { return }
    // After a sleep timer the play reopens the session, which loads at the saved position and
    // would drop the seek above: the offset rides on that start instead. Resuming from where this
    // device already was chooses no place, so a Watch that has since listened on still wins.
    if let pending = freshLocalSessionOnNextPlay,
      isLoaded(itemID: pending.itemID, episodeID: pending.episodeID)
    {
      Task { [weak self] in
        await self?.start(
          itemID: pending.itemID, episodeID: pending.episodeID, fromStart: false,
          origin: .requested, forceFreshSession: false, expectedGeneration: nil,
          initialPosition: isWhereItWas ? nil : offset)
      }
      return
    }
    player.send(.play)
  }
}
