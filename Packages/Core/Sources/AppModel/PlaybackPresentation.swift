import Foundation
import Observation
import Persistence
import SyncEngine

/// Fine-grained projections for the player and list rows. Session ownership stays in PlaybackModel.
@MainActor @Observable final class PlaybackPresentation {
  @ObservationIgnored var onProjectionChange: (() -> Void)?
  private(set) var currentTime: Double = 0
  /// `currentTime` at list cadence: follows the playhead only once it is a minute away, and
  /// settles on it when playback is not running or a new identity loads. Rows draw progress no
  /// finer than a minute, so reading this keeps their bodies off the two-per-second tick.
  private(set) var listPlayheadSeconds: Double = 0
  /// The user's restored playback speed, projected from PlayerCore so presentation surfaces can
  /// update their listening-time captions when the speed picker changes.
  private(set) var playbackRate: Double = 1.0
  /// The retained "last played" item, independent of `activeItemID`; it stays set across `stop()`,
  /// an item ending, and a cold launch that never called `start`. Projects
  /// `PlaybackBookmarkStoring.observeBookmark()` as reported, including `nil` for a missing or
  /// soft-deleted target (see `DefaultPlaybackBookmarkStoring`'s tombstone decision). Only
  /// `logout()`, turning native subscriptions off over an RSS title, and `close()` reset it.
  ///
  /// It stays set when the item is finished: it is the metadata and position source every player
  /// surface reads, and only `nowPlayingIdentity` decides presence. A finished bookmark is never
  /// presented (see `refreshNowPlayingIdentity()`).
  ///
  /// Republished only when something other than the position changes, so the players do not
  /// rebuild on every save. Its `positionSeconds` is therefore stale: read
  /// `displayedItemPositionSeconds` or `displayedPositionSeconds(itemID:episodeID:persisted:)`.
  private(set) var displayedItem: PlaybackBookmark?
  /// The retained bookmark's saved position, or `0` when there is none. Changes on every save of
  /// the retained item, so only a leaf view that prints that item's position should read it.
  private(set) var displayedItemPositionSeconds: Double = 0
  /// What another device reports playing, set by the phone's Watch glue and cleared at its
  /// expiry, so a view reading it re-renders when the indicator lapses.
  var companionDevicePlayback: CompanionDevicePlayback?
  @ObservationIgnored var companionExpiryTask: Task<Void, Never>?
  /// How the expiry waits; a seam so tests need no real time.
  @ObservationIgnored var companionExpiryWait: @MainActor (TimeInterval) async -> Void = { seconds in
    try? await Task.sleep(for: .seconds(seconds))
  }

  /// "Now Playing" for the queue-availability policy: the active session's identity, or once
  /// nothing is active, the retained one the mini-player shows — but only while that bookmark is
  /// unfinished. Keying to `activeItemID` alone would withdraw Play Next/Add to Up Next when
  /// playback stopped, which is when a listener queues the next thing. A finished retained title
  /// has no presence: `nil` here is the "nothing playing" state the mini player and expanded player
  /// leave through and the queue menus fall back to Play for.
  ///
  /// Written only through `refreshNowPlayingIdentity()`, which drops no-change assignments.
  /// Menu readers should only update when the identity changes.
  private(set) var nowPlayingIdentity: ListeningIdentity?

  @ObservationIgnored var bookmarkTask: Task<Void, Never>?
  @ObservationIgnored var nativeSubscriptionsTask: Task<Void, Never>?
  var latestBookmark: PlaybackBookmark?
  var nativeSubscriptionsEnabled: Bool?

  internal func refreshNowPlayingIdentity(itemID activeItemID: String?, episodeID activeEpisodeID: String?) -> Bool {
    let next: ListeningIdentity? =
      if let activeItemID {
        ListeningIdentity.resolving(itemID: activeItemID, episodeID: activeEpisodeID)
      } else if let displayedItem, displayedItem.isFinished == false {
        ListeningIdentity.resolving(itemID: displayedItem.serverItemId, episodeID: displayedItem.episodeID)
      } else {
        nil
      }
    guard next != nowPlayingIdentity else { return false }
    nowPlayingIdentity = next
    return true
  }

  /// The only path that assigns `displayedItem` and its position. Each property is written only
  /// when its own value changes, so a save moves the position without republishing the bookmark.
  internal func setDisplayedItem(_ item: PlaybackBookmark?) {
    let position = item?.positionSeconds ?? 0
    if displayedItemPositionSeconds != position {
      displayedItemPositionSeconds = position
    }
    if Self.bookmarkDiffersBeyondPosition(displayedItem, item) {
      displayedItem = item
    }
  }

  private static func bookmarkDiffersBeyondPosition(
    _ lhs: PlaybackBookmark?, _ rhs: PlaybackBookmark?
  ) -> Bool {
    guard let lhs, let rhs else { return (lhs == nil) != (rhs == nil) }
    return lhs.serverItemId != rhs.serverItemId || lhs.episodeID != rhs.episodeID
      || lhs.episodeTitle != rhs.episodeTitle || lhs.showTitle != rhs.showTitle
      || lhs.title != rhs.title || lhs.author != rhs.author
      || lhs.durationSeconds != rhs.durationSeconds || lhs.isFinished != rhs.isFinished
  }

  /// Projects the retained marker through the native-subscriptions visibility gate. The raw
  /// bookmark remains cached while RSS is disabled so turning the feature back on can restore the
  /// mini-player without starting playback or waiting for a database write. ABS markers remain
  /// visible regardless of the native preference.
  internal func refreshDisplayedBookmarkProjection() {
    guard let nativeSubscriptionsEnabled else { return }
    let nextDisplayedItem: PlaybackBookmark? =
      if nativeSubscriptionsEnabled == false, let latestBookmark,
        PodcastSourceIdentity(itemId: latestBookmark.serverItemId)?.rssFeedId != nil
      {
        nil
      } else {
        latestBookmark
      }
    setDisplayedItem(nextDisplayedItem)
    onProjectionChange?()
  }

  /// Mirrors the equality guard the display path already applied, so a rate tick that changes
  /// nothing still cannot invalidate `playbackRate` observers.
  internal func setPlaybackRate(_ rate: Double) {
    guard playbackRate != rate else { return }
    playbackRate = rate
  }

  /// How far the playhead runs ahead of `listPlayheadSeconds` before list surfaces move.
  internal static let listPlayheadGranularity: Double = 60

  /// `currentTime` is unguarded: position ticks are expected to invalidate on every event.
  /// `listPlayheadSeconds` is guarded; see its declaration.
  internal func setCurrentTime(_ time: Double, phase: PlaybackModel.Phase, settlesListPlayhead: Bool = false) {
    currentTime = time
    let settles =
      settlesListPlayhead || phase != .playing
      || abs(time - listPlayheadSeconds) >= Self.listPlayheadGranularity
    if settles, listPlayheadSeconds != time {
      listPlayheadSeconds = time
    }
  }

  func observeBookmarks(
    _ bookmarkStore: any PlaybackBookmarkStoring,
    reconcile: @escaping @MainActor (PlaybackBookmark?) async -> Void
  ) {
    // The retained-item projection runs in its own task: a screen reading `displayedItem` must not
    // wait behind this model's other I/O, and the DB observation must never be awaited inline
    // inside `apply(displayEvent:)`.
    let bookmarks = bookmarkStore.observeBookmark()
    bookmarkTask = Task { [weak self] in
      for await bookmark in bookmarks {
        guard Task.isCancelled == false, let self else { return }
        self.latestBookmark = bookmark
        self.refreshDisplayedBookmarkProjection()
        await reconcile(bookmark)
      }
    }
  }

  func observeSubscriptions(_ nativePodcastSubscriptions: any NativePodcastSubscriptionsReading) {
    nativeSubscriptionsTask?.cancel()
    let nativeSubscriptions = nativePodcastSubscriptions.observeEnabled()
    nativeSubscriptionsTask = Task { [weak self] in
      for await enabled in nativeSubscriptions {
        guard Task.isCancelled == false, let self else { return }
        self.nativeSubscriptionsEnabled = enabled
        self.refreshDisplayedBookmarkProjection()
      }
    }
  }

  func stopObserving() {
    bookmarkTask?.cancel()
    nativeSubscriptionsTask?.cancel()
  }

  deinit {
    bookmarkTask?.cancel()
    nativeSubscriptionsTask?.cancel()
    companionExpiryTask?.cancel()
  }
}
