import Persistence
import PlayerCore
import SyncEngine

/// Why a voice playback request could not be performed. These cases are
/// payload-free: an App Intents adapter can give Siri a useful generic response without ever
/// carrying an audiobook title, podcast title, author, position, or server identity across the
/// action boundary.
public enum VoicePlaybackActionUnavailabilityReason: Sendable, Equatable {
  case accountUnavailable
  case noBookmark
  case noActivePlayback
  case noChapters
  case startFailed
  /// The named item cannot be started: a widget row's token is unknown, stale, from another
  /// account, or names a selection the account cannot play.
  case itemUnavailable
  /// Extend was asked for with no countdown running. PlayerCore extends a countdown only.
  case noSleepTimer
  /// Next chapter was asked for in the last chapter, where PlayerCore does nothing.
  case noNextChapter
  /// The loaded item takes no Audiobookshelf bookmark: a podcast episode or a device-owned item.
  case notBookmarkable
  /// A bookmark already lies within a second of the playhead.
  case alreadyBookmarked
  /// The bookmark could not be saved.
  case bookmarkFailed
}

/// The complete result visible to platform voice adapters. Playback content stays inside the
/// account-scoped Core graph; only success or a finite, non-sensitive unavailability reason leaves
/// it.
public enum VoicePlaybackActionResult: Sendable, Equatable {
  case performed
  case unavailable(VoicePlaybackActionUnavailabilityReason)
}

/// The AppModel boundary exposed to Siri/App Intents. Class-bound so the App target can retain one
/// account-scoped handler and atomically replace it with the rest of its composition on
/// login/logout.
@MainActor
public protocol VoicePlaybackActionHandling: AnyObject {
  func resumeLastPlayed() async -> VoicePlaybackActionResult
  func pausePlayback() -> VoicePlaybackActionResult
  func skip(by seconds: Double) async -> VoicePlaybackActionResult
  func setSleepTimer(_ duration: SleepTimerDuration) -> VoicePlaybackActionResult
  func play(selection: CompanionSelection) async -> VoicePlaybackActionResult
  func extendSleepTimer(by seconds: Double) -> VoicePlaybackActionResult
  func navigateChapter(forward: Bool) -> VoicePlaybackActionResult
  /// Bookmarks the live playhead of the loaded audiobook. A nil or blank title takes the default
  /// the player's own Add Bookmark gives.
  func addBookmark(title: String?) async -> VoicePlaybackActionResult
}

/// Privacy-safe voice playback orchestration over the same `PlaybackModel` and PlayerCore
/// controller used by the in-app player.
///
/// Cold resume/skip reads a fresh local bookmark snapshot rather than waiting for
/// `PlaybackModel.displayedItem`'s observation task. Persistence resolves it against the account
/// row and a live local item/episode, so a stale projection from an earlier composition is never
/// treated as owned by the current account.
@MainActor
public final class VoicePlaybackActions: VoicePlaybackActionHandling {
  private let playback: PlaybackModel
  private let player: any PlaybackControlling
  /// Whether the composition that built this handler can play at all (setup and removal cannot).
  /// The account is not consulted: podcasts-only plays with no account row.
  private let canPlayPlayback: Bool
  private let bookmarkStore: any PlaybackBookmarkStoring
  /// Starts a named selection with the graph and RSS-scope checks the Watch already relies on.
  /// Built here, per graph, so a widget's play works whether or not a Watch is paired.
  private let selectionStarter: CompanionPlaybackActions
  /// Nil where no composition wires bookmarks (CarPlay); adding then fails as unsaved.
  private let audioBookmarks: (any AudioBookmarkIntents)?
  /// The player's one-tap title for a position, so a voice bookmark reads like a tapped one.
  private let defaultBookmarkTitle: @MainActor (_ position: Double, _ chapters: [PlaybackChapter]) -> String

  public init(
    playback: PlaybackModel,
    player: any PlaybackControlling,
    canPlayPlayback: Bool,
    bookmarkStore: any PlaybackBookmarkStoring,
    audioBookmarks: (any AudioBookmarkIntents)? = nil,
    defaultBookmarkTitle:
      @escaping @MainActor (_ position: Double, _ chapters: [PlaybackChapter])
      -> String = { _, _ in "Bookmark" }
  ) {
    self.playback = playback
    self.player = player
    self.canPlayPlayback = canPlayPlayback
    self.bookmarkStore = bookmarkStore
    self.audioBookmarks = audioBookmarks
    self.defaultBookmarkTitle = defaultBookmarkTitle
    self.selectionStarter = CompanionPlaybackActions(
      playback: playback, player: player, canPlayPlayback: canPlayPlayback)
  }

  public func resumeLastPlayed() async -> VoicePlaybackActionResult {
    guard playbackIsAdmitted else { return .unavailable(.accountUnavailable) }

    if let active = activeIdentity {
      let failuresBefore = playback.startFailureCount
      await playback.start(itemID: active.itemID, episodeID: active.episodeID)
      guard playbackIsAdmitted else { return .unavailable(.accountUnavailable) }
      let thisStartFailed = playback.startFailure != nil && playback.startFailureCount != failuresBefore
      guard !thisStartFailed,
        playback.isLoaded(itemID: active.itemID, episodeID: active.episodeID)
      else {
        return .unavailable(.startFailed)
      }
      return .performed
    }

    // An in-flight in-app start has selected an identity but has not loaded it yet. Starting a
    // second session here would race that work; there is no active player for the voice request to
    // control yet.
    guard playback.activeItemID == nil else { return .unavailable(.noActivePlayback) }
    guard let bookmark = await ownedBookmark() else {
      return playbackIsAdmitted
        ? .unavailable(.noBookmark)
        : .unavailable(.accountUnavailable)
    }

    await playback.start(itemID: bookmark.serverItemId, episodeID: bookmark.episodeID)
    guard playbackIsAdmitted else { return .unavailable(.accountUnavailable) }
    guard playback.isLoaded(itemID: bookmark.serverItemId, episodeID: bookmark.episodeID) else {
      return .unavailable(.startFailed)
    }
    // `start` has already loaded the position resolved by `PlaybackSessionCoordinator`, which
    // merges this device's saved progress with the `/play` response. Seeking back to the bookmark
    // snapshot fetched before that merge could regress a newer server position.
    return .performed
  }

  /// What `resumeLastPlayed` would start, read without starting it. Nil when it would start
  /// nothing.
  public func resumeTarget() async -> (itemID: String, episodeID: String?)? {
    guard playbackIsAdmitted else { return nil }
    if let active = activeIdentity { return active }
    guard playback.activeItemID == nil, let bookmark = await ownedBookmark() else { return nil }
    return (bookmark.serverItemId, bookmark.episodeID)
  }

  public func pausePlayback() -> VoicePlaybackActionResult {
    guard playbackIsAdmitted else { return .unavailable(.accountUnavailable) }
    guard activeIdentity != nil else { return .unavailable(.noActivePlayback) }
    // Voice pause must be idempotent. `.toggle` could start playback when Siri handles a delayed
    // request after the player has already paused.
    player.send(.pause)
    return .performed
  }

  public func skip(by seconds: Double) async -> VoicePlaybackActionResult {
    guard playbackIsAdmitted else { return .unavailable(.accountUnavailable) }
    let finiteSeconds = seconds.isFinite ? seconds : 0

    if let active = activeIdentity {
      await playback.skip(itemID: active.itemID, episodeID: active.episodeID, by: finiteSeconds)
      guard playbackIsAdmitted else { return .unavailable(.accountUnavailable) }
      return .performed
    }

    guard playback.activeItemID == nil else { return .unavailable(.noActivePlayback) }
    guard let bookmark = await ownedBookmark() else {
      return playbackIsAdmitted
        ? .unavailable(.noBookmark)
        : .unavailable(.accountUnavailable)
    }

    await playback.start(itemID: bookmark.serverItemId, episodeID: bookmark.episodeID)
    guard playbackIsAdmitted else { return .unavailable(.accountUnavailable) }
    guard playback.isLoaded(itemID: bookmark.serverItemId, episodeID: bookmark.episodeID) else {
      return .unavailable(.startFailed)
    }
    // As with cold resume, use the position PlayerCore just loaded from the coordinator's merge,
    // not the older bookmark snapshot that was needed only to identify what to start.
    playback.seek(
      itemID: bookmark.serverItemId,
      toGlobalOffset: Self.normalizedPosition(player.state.globalPosition + finiteSeconds))
    return .performed
  }

  public func setSleepTimer(_ duration: SleepTimerDuration) -> VoicePlaybackActionResult {
    guard playbackIsAdmitted else { return .unavailable(.accountUnavailable) }
    guard activeIdentity != nil else { return .unavailable(.noActivePlayback) }
    let countsChapters =
      switch duration {
      case .endOfChapter, .endOfChapters: true
      default: false
      }
    if countsChapters, player.quickActions.item?.hasChapters != true {
      // PlayerCore otherwise falls back to the end of the whole item, which would make a spoken
      // “end of chapter” confirmation materially untrue.
      return .unavailable(.noChapters)
    }
    player.send(.setSleepTimer(duration))
    return .performed
  }

  public func play(selection: CompanionSelection) async -> VoicePlaybackActionResult {
    guard playbackIsAdmitted else { return .unavailable(.accountUnavailable) }
    switch await selectionStarter.start(selection) {
    case .accepted:
      return .performed
    case .rejected(.accountUnavailable):
      return .unavailable(.accountUnavailable)
    case .rejected(.invalidSelection):
      return .unavailable(.itemUnavailable)
    case .rejected(.preparationFailed), .rejected(.cancelled), .rejected(.staleRequest),
      .rejected(.noActivePlayback), .rejected(.invalidPosition), .rejected(.invalidRate):
      // Only the first three can come from a start; none of them means the item is wrong.
      return .unavailable(.startFailed)
    }
  }

  public func extendSleepTimer(by seconds: Double) -> VoicePlaybackActionResult {
    guard playbackIsAdmitted else { return .unavailable(.accountUnavailable) }
    guard activeIdentity != nil else { return .unavailable(.noActivePlayback) }
    // PlayerCore silently ignores an extension of anything but a countdown, and of a non-positive
    // or non-finite amount; refusing here keeps a confirmation from claiming a change that did not
    // happen. No intent sends a non-positive amount.
    guard seconds.isFinite, seconds > 0,
      case .countdown = player.state.sleepTimer.mode
    else { return .unavailable(.noSleepTimer) }
    player.send(.extendSleepTimer(by: seconds))
    return .performed
  }

  /// Acts on the loaded session only, like pause; PlayerCore's next and previous rules (previous
  /// restarts a chapter more than a few seconds in) stay the source of truth.
  public func navigateChapter(forward: Bool) -> VoicePlaybackActionResult {
    guard playbackIsAdmitted else { return .unavailable(.accountUnavailable) }
    guard activeIdentity != nil else { return .unavailable(.noActivePlayback) }
    guard player.quickActions.item?.hasChapters == true, let chapters = player.state.item?.chapters
    else { return .unavailable(.noChapters) }
    if forward, chapters.nextChapter(after: player.state.globalPosition) == nil {
      return .unavailable(.noNextChapter)
    }
    let move: PlayerIntent = forward ? .nextChapter : .previousChapter
    if !playback.keepMoveWhileReopening(move) { player.send(move) }
    return .performed
  }

  /// Goes through `AudioBookmarksModel.addBookmark`, the player's own add, so the write, its
  /// whole-second rounding and the nearby-bookmark rule are the same.
  public func addBookmark(title: String?) async -> VoicePlaybackActionResult {
    guard playbackIsAdmitted else { return .unavailable(.accountUnavailable) }
    guard let active = activeIdentity else { return .unavailable(.noActivePlayback) }
    guard AudioBookmarksModel.isBookmarkable(itemID: active.itemID, episodeID: active.episodeID)
    else { return .unavailable(.notBookmarkable) }
    guard let audioBookmarks else { return .unavailable(.bookmarkFailed) }
    let position = Self.normalizedPosition(player.state.globalPosition)
    let spoken = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let resolvedTitle =
      spoken.isEmpty
      ? defaultBookmarkTitle(position, player.state.item?.chapters.chapters ?? []) : spoken
    let model = AudioBookmarksModel(itemID: active.itemID, intents: audioBookmarks)
    switch await model.addBookmark(at: position, title: resolvedTitle) {
    case .added: return .performed
    case .alreadyBookmarked: return .unavailable(.alreadyBookmarked)
    case .failed: return .unavailable(.bookmarkFailed)
    }
  }

  private var playbackIsAdmitted: Bool {
    canPlayPlayback && playback.isQuiescedForLogout == false
  }

  private var activeIdentity: (itemID: String, episodeID: String?)? {
    guard let itemID = playback.activeItemID,
      playback.isLoaded(itemID: itemID, episodeID: playback.activeEpisodeID)
    else { return nil }
    return (itemID, playback.activeEpisodeID)
  }

  /// Re-checks account ownership after the suspension as well as before it. Logout can begin while
  /// the database read is queued; a bookmark fetched by that now-obsolete request must never start
  /// playback afterward.
  private func ownedBookmark() async -> PlaybackBookmark? {
    guard playbackIsAdmitted else { return nil }
    let bookmark = await bookmarkStore.fetchBookmark()
    guard playbackIsAdmitted else { return nil }
    return bookmark
  }

  private static func normalizedPosition(_ position: Double) -> Double {
    guard position.isFinite else { return 0 }
    return max(0, position)
  }
}
