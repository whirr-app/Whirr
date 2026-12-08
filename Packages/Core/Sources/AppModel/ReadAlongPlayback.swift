import Foundation

/// The book's audio as read-along follows it. Every member is keyed on the
/// reader's item and answers nil or false unless that item is the loaded book with local files, so
/// a book switched in the player can never drive this reader's highlight. Nothing here pauses.
@MainActor
public protocol ReadAlongPlayback: AnyObject {
  /// The loaded book's files, or nil for a streamed book or another item.
  func source(itemID: String) -> LookBackSource?
  /// The playhead on the book's clock, or nil unless `itemID` is loaded with local files.
  func playhead(itemID: String) -> Double?
  /// The listener's intent to play this item, not the buffering phase.
  func isPlaying(itemID: String) -> Bool
  /// The live rate.
  func rate(itemID: String) -> Double
  /// A value at least every playhead tick while it lasts; finishes only when cancelled.
  func changes() -> AsyncStream<Void>
}

/// `ReadAlongPlayback` over the app's player.
@MainActor
public final class PlaybackReadAlongAudio: ReadAlongPlayback {
  /// How often `changes()` wakes: the player's foreground tick.
  static let tick: Duration = .milliseconds(500)

  private let playback: PlaybackModel

  public init(playback: PlaybackModel) {
    self.playback = playback
  }

  public func source(itemID: String) -> LookBackSource? {
    guard let source = playback.loadedLookBack, source.itemID == itemID,
      playback.loadedItemID == itemID
    else { return nil }
    return source
  }

  public func playhead(itemID: String) -> Double? {
    source(itemID: itemID) == nil ? nil : playback.currentTime
  }

  public func isPlaying(itemID: String) -> Bool {
    source(itemID: itemID) != nil && playback.isPlaybackIntended(for: itemID)
  }

  public func rate(itemID: String) -> Double {
    playback.effectiveRate(for: itemID)
  }

  /// Polls at the player's tick rather than observing: the playhead moves every tick anyway, and
  /// a poll cannot miss a change made outside observation.
  public func changes() -> AsyncStream<Void> {
    AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
      let task = Task { @MainActor in
        while Task.isCancelled == false {
          continuation.yield()
          try? await Task.sleep(for: Self.tick)
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }
}
