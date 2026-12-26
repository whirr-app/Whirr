import CoreSupport
import Foundation
import Observation
import Persistence
import PlayerCore
import SyncEngine

/// The same title can be reloaded or regain ownership after a failed feed removal.
/// Read this from the session owner whenever asynchronous work returns.
struct LoadedPlaybackContext: Equatable, Sendable {
  let itemID: String
  let episodeID: String?
  let generation: Int
}

/// The playback coordinator and, together with `NavigationModel.PlayerPresentation`, the global
/// presentation state the shell's mini-player renders (see ARCHITECTURE.md). The only AppModel
/// type that sees both `PlaybackSyncing` (SyncEngine) and `PlaybackControlling` (PlayerCore). Maps
/// `PreparedPlayback` into PlayerCore's descriptors, forwards every PlayerCore progress event to
/// `PlaybackSyncing` (persist transaction and cadence state machine), and owns all player copy
/// (`PlaybackCopy`). `RootModel` constructs one instance shared across sections.
@MainActor
@Observable
public final class PlaybackModel: LogoutPreflighting {

  /// Coarse display phase, narrower than PlayerCore's `PlayerPhase` in one place: `.ready`
  /// (loaded, never yet played) folds into `.paused`. A start that plays issues `.play` right
  /// behind `.load`, so that gap needs no copy; a start asked not to play (a Look Back load, a
  /// continuation prepared after a finish) stays `.paused` once the load settles. `.stalled` is
  /// distinct from ordinary buffering because it has reached a terminal deadline. `.failed` splits
  /// into `.recoverableError` and `.unrecoverableError` so `retry()` (legal only from the former)
  /// and its copy stay distinct.
  public enum Phase: Sendable, Equatable {
    case idle
    case preparing
    case buffering
    case stalled
    case playing
    case paused
    case seeking
    case recoverableError
    case unrecoverableError
    case ended
  }

  @ObservationIgnored public var authorizePlaybackStart:
    (@MainActor (String, String?) async -> PlaybackStartAuthorization)?

  public private(set) var phase: Phase = .idle
  /// The item the shell has selected for presentation. During `start`, this changes immediately
  /// so the UI can transition to the requested item while session preparation is in flight.
  public private(set) var activeItemID: String?
  public private(set) var activeEpisodeID: String?
  /// The item actually handed to PlayerCore. Unlike `activeItemID`, this does not change until
  /// preparation succeeds and `.load` is sent, so stale player state can never be mistaken for
  /// the newly requested item.
  public private(set) var loadedItemID: String?
  public private(set) var loadedEpisodeID: String?
  /// Whether the item currently handed to PlayerCore depends on the remote server while playing.
  /// Stored separately from PlayerCore's state so SwiftUI surfaces observe the source kind without
  /// becoming dependents of the player's position ticks.
  public private(set) var isStreamingSource = false
  let presentation = PlaybackPresentation()
  public var currentTime: Double { presentation.currentTime }
  public var listPlayheadSeconds: Double { presentation.listPlayheadSeconds }
  public var playbackRate: Double { presentation.playbackRate }
  public var displayedItem: PlaybackBookmark? { presentation.displayedItem }
  public var displayedItemPositionSeconds: Double { presentation.displayedItemPositionSeconds }
  public var companionDevicePlayback: CompanionDevicePlayback? { presentation.companionDevicePlayback }
  public var nowPlayingIdentity: ListeningIdentity? { presentation.nowPlayingIdentity }

  /// Whether the user currently intends playback to be running (`PlayerState.isPlaybackIntended`).
  /// The play/pause affordances render this, not `phase`, which flaps through `buffering`/`seeking`
  /// around every play and seek on a real stream and glitches the icon. Reads through to the player
  /// so it cannot drift from the reducer's last accepted intent.
  ///
  /// Read via `PlaybackControlling.isPlaybackIntended`, never `state.isPlaybackIntended`: `state`
  /// carries the playhead and is republished on every engine tick, making a surface a dependent of
  /// the position.
  public var isPlaybackIntended: Bool { player.isPlaybackIntended }

  /// Item-scoped playback intent for player surfaces. A newly requested item must not inherit
  /// the previous loaded item's playing/paused control state while preparation is in flight.
  public func isPlaybackIntended(for itemID: String) -> Bool {
    activeItemID == itemID && loadedItemID == itemID
      && activeEpisodeID == loadedEpisodeID && player.isPlaybackIntended
  }

  /// A show can have overlapping requests before PlayerCore receives play. Keep the resume
  /// prompt hidden until every request settles, then follow intent through buffering and seeks.
  internal var pendingEpisodeStarts: [String: Int] = [:]

  public func isStartingOrPlayingEpisode(for itemID: String) -> Bool {
    pendingEpisodeStarts[itemID] != nil || isPlaybackIntended(for: itemID)
  }

  /// Whether PlayerCore has exactly this item/episode loaded and active. Unlike
  /// `nowPlayingIdentity` this goes false on `stop()` instead of answering with the retained
  /// bookmark, so a paused session ("resume this one") differs from a remembered one ("prepare a
  /// new one").
  public func isLoaded(itemID: String, episodeID: String?) -> Bool {
    activeItemID == itemID && loadedItemID == itemID
      && activeEpisodeID == loadedEpisodeID && activeEpisodeID == episodeID
  }

  /// Episode-scoped intent, for per-episode affordances. `isPlaybackIntended(for:)` answers for the
  /// show, which every episode shares, so a podcast surface keyed to it would light up episode B
  /// while episode A is running.
  public func isPlaybackIntended(for itemID: String, episodeID: String?) -> Bool {
    isLoaded(itemID: itemID, episodeID: episodeID) && player.isPlaybackIntended
  }

  /// The speed a given title would play at: its own override, or the default it inherits.
  ///
  /// Every "time left" caption must use this, not `playbackRate`, the live rate of whatever is
  /// loaded (resetting to 1× when PlayerCore goes idle), which quotes a title at another title's
  /// speed. Synchronous (in-memory map), so a scrolling carousel never awaits per row.
  public func effectiveRate(for itemID: String?) -> Double {
    rateCoordinator?.effectiveRate(forItemID: itemID) ?? playbackRate
  }

  public func hasRateOverride(for itemID: String?) -> Bool {
    rateCoordinator?.hasOverride(forItemID: itemID) ?? false
  }
  /// Set only right after playback fails to prepare a session. A screen surfaces it once and
  /// dismisses it when the user acknowledges the reason; a fresh `start` also clears it.
  public private(set) var startFailure: PlaybackStartFailure?
  /// Counts installed start failures, so a caller can tell a failure its own start raised from
  /// one an earlier start left behind.
  @ObservationIgnored internal private(set) var startFailureCount = 0
  /// The reason on its own, for callers that only need to know a start did not take, such as the
  /// sheet and player bindings that must not raise a surface for a title that never began.
  public var startFailureMessage: String? { startFailure?.message }
  /// Set once by `logout()` and never cleared. A fresh `PlaybackModel` (next launch, after a
  /// fresh login) does not carry it forward.
  public private(set) var isQuiescedForLogout = false

  /// Sampled on demand. A reachability change alone must never restart a stream.
  @ObservationIgnored public var serverReachability: @MainActor () -> ServerReachability = { .unknown }

  /// Whether a title cannot play right now because the device is offline and its audio is not on
  /// disk (`OfflinePlayability`). Composition binds it; `nil` gates nothing.
  @ObservationIgnored public var isUnplayableOffline: (@MainActor (String, String?) -> Bool)?

  internal let sync: any PlaybackSyncing
  internal let player: any PlaybackControlling
  @ObservationIgnored internal var account: any AccountLifecycle
  internal let appLifecycle: any AppLifecycle
  internal let bookmarkStore: any PlaybackBookmarkStoring
  @ObservationIgnored internal var nativePodcastSubscriptions: any NativePodcastSubscriptionsReading
  let queue: PlaybackQueueCoordinator
  @ObservationIgnored internal var requestReachabilityProbe: @Sendable () -> Void
  let promotion: PlaybackDownloadPromotion
  let enhancements: PlaybackAudioEnhancements

  public var lastSkip: PlaybackSkipReceipt? { enhancements.lastSkip }
  public var adAnalysisStatus: PlaybackAdAnalysisStatus { enhancements.adAnalysisStatus }
  public var adBreaks: AdSkipBreaks? { enhancements.adBreaks }
  public var trimStatus: PlaybackTrimStatus { enhancements.trimStatus }

  public func skipsAd(itemID: String, episodeID: String?, forwardSeconds: Int) -> Bool {
    episodeID != nil && isLoaded(itemID: itemID, episodeID: episodeID)
      && player.skipsAd(forwardSeconds: forwardSeconds)
  }

  public func checkLoadedEpisodeForAds() { enhancements.checkLoadedEpisodeForAds() }
  public func undoLastSkip() { enhancements.undoLastSkip() }

  public func undoSkippedRange(_ range: TranscriptAdRange, itemID: String, episodeID: String?) {
    enhancements.undoSkippedRange(range, itemID: itemID, episodeID: episodeID)
  }

  public var adBreakPreviewIdentity: ListeningIdentity? {
    guard loadedItemID == nil || enhancements.isAwaitingAdBreaks,
      let identity = nowPlayingIdentity, let episodeID = identity.episodeID,
      let bookmark = displayedItem, !bookmark.isFinished,
      bookmark.serverItemId == identity.itemID, bookmark.episodeID == episodeID
    else { return nil }
    return identity
  }

  /// The loaded book's files and chapters, when it plays from a complete download. Means "local
  /// audio exists" to Read from here and read-along. Nil for an episode, a stream, or nothing
  /// loaded.
  public internal(set) var loadedLookBack: LookBackSource?
  /// The loaded book's session stream resources and chapters, when it streams. Only Look Back reads
  /// it, through `lookBackSource(for:)`. Nil for an episode, a local book, or nothing loaded.
  public internal(set) var loadedStreamedLookBack: LookBackSource?
  public var upNextAfterChapter: Bool { queue.upNextAfterChapter }
  public var playingQueueChapter: ListeningQueueChapter? { queue.playingQueueChapter }
  /// Called when a sleep timer pauses an audiobook, the moment a listener has lost their place.
  /// The app's Look Back tip records it durably here rather than by observing state, because the
  /// app may not be foregrounded again before the system ends it.
  @ObservationIgnored public var onBookSleepTimerPause: (@MainActor () -> Void)?
  /// Every accepted progress event of the loaded item, with the rate read at ingest, for sleep
  /// rewind's trace and offer (`SleepRewindOfferModel`). Separate from `onBookSleepTimerPause`,
  /// which is single-slot and belongs to the Look Back tip.
  @ObservationIgnored internal var onTraceEvent: (@MainActor (PlaybackProgressEvent, Double) -> Void)?
  /// The owner of per-title and default playback speed. Optional only so tests can construct this
  /// model without one; production always supplies it. Without it every title resolves to
  /// whatever PlayerCore already holds.
  @ObservationIgnored internal var rateCoordinator: PlaybackRateCoordinator?
  // An explicit choice can supersede a start before it owns a playback generation.
  @ObservationIgnored internal var startRequest = 0
  /// Starts asked for that have not finished. One owns no generation until it has been authorised.
  @ObservationIgnored internal var startsUnderWay = 0
  internal var playbackGeneration = 0
  /// The model generation that installed the currently loaded PlayerCore item. Active and loaded
  /// identity can stay equal while a stalled same-item replacement awaits a fresh session; this
  /// token stops old events in that window being stamped as the new start.
  internal var loadedPlaybackGeneration: Int?
  /// The model generation whose downloaded copy has already replaced its streamed player item.
  /// Track auto-advance does not change this model generation, so it cannot accidentally turn a
  /// gapless next-track load into a whole-item swap.
  @ObservationIgnored internal var promotedGeneration: Int?
  /// Serializes each `start` through its final durable cleanup. A newer request takes the visible
  /// generation immediately but cannot enter SyncEngine until a displaced successful request has
  /// closed its now-unplayable session. Without this ordering, SyncEngine could see old-start,
  /// new-start, old-stop, and the old request's cleanup would close the new session.
  @ObservationIgnored internal var startOperationTail: Task<Void, Never>?
  internal var completedGeneration: Int?
  @ObservationIgnored public var podcastCutSettings: (any PodcastCutReading)?
  /// A detail-screen chapter/history jump that arrives after `start` has made the item active but
  /// before its session has finished preparing. `seek(itemID:toGlobalOffset:)` rejects that window
  /// (PlayerCore still holds the previous item), so dropping the target would resume at the
  /// server's position, not the tapped row. Generation-scoped so a late preparation for a
  /// displaced item cannot consume it.
  internal var pendingStartSeek: (itemID: String, episodeID: String?, generation: Int, offset: Double)?
  /// Moves made while the loaded title is being opened again, in order (`keepMoveWhileReopening`).
  internal var movesWhileReopening: (generation: Int, moves: [(intent: PlayerIntent, canFinish: Bool)])?
  /// The loaded, paused title's next play must prepare a new session instead of taking the
  /// resumable fast path. Set when a timer expiry closes a local session, and when a peer device
  /// takes the title over (`CompanionPlaybackHandoff`): the phone's in-memory position is then
  /// stale, and only a start asks the peer and reads the server's position.
  internal var freshLocalSessionOnNextPlay: (itemID: String, episodeID: String?)?
  /// The loaded, paused stream was paused while it was buffering, before any audio came back, so
  /// its item may be dead (an expired stamped credential, a dropped connection) with nothing to
  /// say so: AVFoundation can wait on a dead stream without failing it. Its next play prepares a
  /// new session rather than restarting the same item. Set by `setPhase`, cleared by `setLoaded`.
  internal var freshStreamSessionOnNextPlay: (itemID: String, episodeID: String?)?
  /// When this phone last heard a title itself: stamped by progress events that carry
  /// listening, never by a load, a seek or progress synced from elsewhere. Unobserved, as it moves
  /// with every tick and the Watch publication already follows those.
  @ObservationIgnored internal var lastListen: (itemID: String, episodeID: String?, at: Date)?
  /// The identity that failed to prepare. Requested failures clear the active identity for the
  /// alert, while queue-advance failures retain it for the player's recovery banner.
  internal var failedStartIdentity: (itemID: String, episodeID: String?)?
  /// The run intent of the failed start, so Retry of a failed list Play still begins the run.
  internal var failedStartRun: RunIntent?
  /// The Up Next extent of the failed start, so Retry of a failed chapter row replays that chapter
  /// and consumes its row instead of playing the book on from its saved position.
  internal var failedStartExtent: QueueStartExtent?

  @ObservationIgnored internal var eventBridge: PlaybackEventBridge?

  @ObservationIgnored internal var recoveryTask: Task<Void, Never>?
  @ObservationIgnored internal var stalledRecoveryTask: Task<Void, Never>?
  /// Continuation decisions taken when nothing is presented have no surface to report to, so they
  /// are recorded here instead.
  static let log = CoreLogging.logger(category: "Playback")

  // MARK: - State mutation (the only code that may assign the observable state above)

  /// Changes the display phase and owns the buffering probe's episode boundaries. Repeated ticks
  /// in the same phase leave the existing task alone; every transition away from buffering
  /// cancels it before any later event can observe the old episode.
  internal func setPhase(_ nextPhase: Phase) {
    guard phase != nextPhase else { return }
    let previousPhase = phase
    phase = nextPhase
    noteStreamWaitOutcome(from: previousPhase, to: nextPhase)
    if nextPhase == .buffering, isStreamingSource {
      eventBridge?.armBufferingProbe(
        .init(modelGeneration: playbackGeneration, itemID: loadedItemID, episodeID: loadedEpisodeID))
    } else {
      eventBridge?.cancelBufferingProbe()
    }
    promotion.phaseChanged(nextPhase)
  }

  /// A buffering stream that reaches `.paused` was paused by the listener before it recovered
  /// (recovery goes to `.playing`). Read from the phase, not the pause command, because a
  /// lock-screen or headphone pause never passes through this model.
  private func noteStreamWaitOutcome(from previousPhase: Phase, to nextPhase: Phase) {
    switch nextPhase {
    case .paused where previousPhase == .buffering && isStreamingSource:
      if let loadedItemID {
        freshStreamSessionOnNextPlay = (itemID: loadedItemID, episodeID: loadedEpisodeID)
      }
    case .playing, .idle, .ended:
      freshStreamSessionOnNextPlay = nil
    default:
      break
    }
  }

  private var loadedContext: LoadedPlaybackContext? {
    guard !isQuiescedForLogout, let loadedItemID, let loadedPlaybackGeneration else { return nil }
    return LoadedPlaybackContext(
      itemID: loadedItemID, episodeID: loadedEpisodeID, generation: loadedPlaybackGeneration)
  }

  /// The one place the loaded identity and source kind move. The rate coordinator must be told:
  /// whether a speed change is heard depends on which title PlayerCore holds, and three of four
  /// callers are stop/end/logout paths where forgetting would aim a later mutation at a title no
  /// longer playing. Clearing here also cancels a pending probe before a replacement inherits it.
  ///
  /// `isStreaming` has no default: a default gives un-updated callers a silently wrong answer (the
  /// failure mode `NowPlayingItemInfoProviding` records), and a stream claiming to be local can
  /// never raise an offline affordance.
  internal func setLoaded(
    itemID: String?, episodeID: String?, isStreaming: Bool, generation: Int? = nil
  ) {
    eventBridge?.cancelBufferingProbe()
    freshStreamSessionOnNextPlay = nil
    let keepsHandOff =
      (itemID == loadedItemID && episodeID == loadedEpisodeID)
      || (itemID != nil && episodeID == nil && itemID == chapterHandOffItemID)
    if keepsHandOff == false { queue.forgetChapterHandOff() }
    loadedItemID = itemID
    loadedEpisodeID = episodeID
    loadedPlaybackGeneration = itemID == nil ? nil : generation
    let nextIsStreamingSource = itemID != nil && isStreaming
    if isStreamingSource != nextIsStreamingSource {
      isStreamingSource = nextIsStreamingSource
    }
    promotion.observe(streaming: nextIsStreamingSource ? loadedContext : nil) { [weak self] context in
      await self?.handleCompletedDownload(context)
    }
    enhancements.reset(isUnload: itemID == nil)
    if loadedLookBack != nil { loadedLookBack = nil }
    if loadedStreamedLookBack != nil { loadedStreamedLookBack = nil }
    rateCoordinator?.itemDidLoad(itemID)
  }

  /// The one place `activeItemID`/`activeEpisodeID` move together, so `nowPlayingIdentity` cannot
  /// be left behind by a path that forgot to update it.
  internal func setActive(itemID: String?, episodeID: String?) {
    activeItemID = itemID
    activeEpisodeID = episodeID
    refreshNowPlayingIdentity()
  }

  internal func refreshNowPlayingIdentity() {
    let changed = presentation.refreshNowPlayingIdentity(itemID: activeItemID, episodeID: activeEpisodeID)
    // A choice made before the first play is for the title shown then.
    if changed, loadedItemID == nil { queue.forgetChapterHandOff() }
  }

  /// The only path that assigns `startFailure`. Callers in the session and queue extensions cannot
  /// reach the setter directly, so failure presentation has one owner.
  internal func setStartFailure(_ failure: PlaybackStartFailure?) {
    if failure != nil { startFailureCount += 1 }
    startFailure = failure
  }

  /// The position a screen prints for an item or episode: the live playhead while PlayerCore has
  /// that identity loaded, the retained bookmark's position while it is merely retained, and
  /// `persisted` otherwise.
  ///
  /// Call it from the leaf view that prints the position, not a list's parent body: a row for any
  /// other identity reads neither, so ticks and saves do not rebuild it.
  public func displayedPositionSeconds(
    itemID: String, episodeID: String?, persisted: Double
  ) -> Double {
    displayedPositionSeconds(itemID: itemID, episodeID: episodeID) ?? persisted
  }

  /// The same position, or nil when the player neither has the identity loaded nor retains it, for
  /// a reader that must tell "at the start" from "never started".
  public func displayedPositionSeconds(itemID: String, episodeID: String?) -> Double? {
    if loadedItemID == itemID, loadedEpisodeID == episodeID {
      return currentTime
    }
    if let displayedItem, displayedItem.serverItemId == itemID,
      displayedItem.episodeID == episodeID
    {
      return displayedItemPositionSeconds
    }
    return nil
  }

  /// `displayedPositionSeconds` for a list row, progress bar or remaining-time caption: the loaded
  /// identity resolves to `listPlayheadSeconds`, so the reader re-runs about once a minute while
  /// playing rather than on every tick. Use `displayedPositionSeconds` only where a position is
  /// printed to the second (the players).
  public func listPositionSeconds(
    itemID: String, episodeID: String?, persisted: Double
  ) -> Double {
    if loadedItemID == itemID, loadedEpisodeID == episodeID {
      return listPlayheadSeconds
    }
    return displayedPositionSeconds(itemID: itemID, episodeID: episodeID, persisted: persisted)
  }

  /// True while an RSS episode owns the active playback request, including preparation and
  /// buffering before PlayerCore has installed it. A retained bookmark alone is not active.
  public var isActiveNativePodcastPlayback: Bool {
    guard
      let itemID = activeItemID,
      activeEpisodeID != nil
    else { return false }
    if PodcastSourceIdentity(itemId: itemID)?.rssFeedId != nil { return true }
    return false
  }

  /// Latches the terminal logout state. One-way by construction: there is no un-quiesce.
  internal func markQuiescedForLogout() {
    isQuiescedForLogout = true
  }

  public init(
    sync: any PlaybackSyncing, player: any PlaybackControlling, account: any AccountLifecycle,
    appLifecycle: any AppLifecycle, bookmarkStore: any PlaybackBookmarkStoring = NoOpPlaybackBookmarkStoring(),
    nativePodcastSubscriptions: any NativePodcastSubscriptionsReading =
      NoOpNativePodcastSubscriptionsReading(),
    listeningQueue: any ListeningQueueStoring = NoOpListeningQueueStore(),
    queueReading: any ListeningQueueReading = NoOpListeningQueueStore(),
    rateCoordinator: PlaybackRateCoordinator? = nil,
    requestReachabilityProbe: @escaping @Sendable () -> Void = {},
    bufferingClock: any PlaybackBufferingClock = SystemPlaybackBufferingClock(),
    downloadReading: (any DownloadReading)? = nil,
    skipRanges: (any PlaybackSkipRangeSource)? = nil,
    timeSaved: (any TimeSavedRecording)? = nil,
    trim: PlaybackTrimDependencies? = nil,
    continuation: any PlaybackContinuationSource = NoOpPlaybackContinuationSource()
  ) {
    self.sync = sync
    self.player = player
    self.account = account
    self.appLifecycle = appLifecycle
    self.bookmarkStore = bookmarkStore
    self.nativePodcastSubscriptions = nativePodcastSubscriptions
    queue = PlaybackQueueCoordinator(player: player, store: listeningQueue, continuation: continuation)
    self.rateCoordinator = rateCoordinator
    self.requestReachabilityProbe = requestReachabilityProbe
    promotion = PlaybackDownloadPromotion(downloadReading: downloadReading)
    enhancements = PlaybackAudioEnhancements(
      player: player, skipRanges: skipRanges, timeSaved: timeSaved, trim: trim)
    queue.loadedItem = { [weak self] in
      guard let self, !self.isQuiescedForLogout, let itemID = self.loadedItemID else { return nil }
      return (itemID, self.loadedEpisodeID)
    }
    queue.isUnplayableOffline = { [weak self] itemID, episodeID in
      self?.isUnplayableOffline?(itemID, episodeID) ?? false
    }
    enhancements.loadedContext = { [weak self] in self?.loadedContext }
    presentation.setPlaybackRate(player.state.rate)

    // Launch recovery must finish before any play intent is accepted. Kicked off once, up front,
    // so `start` can await it rather than every call site remembering to.
    recoveryTask = Task { await sync.recoverOpenSessions() }

    let bridge = PlaybackEventBridge(
      events: player.progressEvents,
      sync: sync,
      bufferingClock: bufferingClock,
      ingest: { [weak self] event in self?.ingest(progressEvent: event) },
      isCurrent: { [weak self] envelope in self?.isCurrent(envelope) == true },
      onLocalTimerExpiry: { [weak self] envelope in self?.handleLocalTimerExpiry(envelope) },
      onCompletion: { [weak self, sync] envelope, shouldAdvance in
        guard let queue = self?.queue else { return }
        await Self.driveCompletion(
          model: { [weak self] in self }, sync: sync, queue: queue, envelope: envelope, shouldAdvance: shouldAdvance)
      },
      onSegmentEnd: { [weak self] envelope in
        await Self.driveSegmentAdvance(
          model: { [weak self] in self }, envelope: envelope)
      },
      onBufferingProbeElapsed: { [weak self] token in self?.handleBufferingProbeElapsed(token) })
    eventBridge = bridge
    bridge.start()

    presentation.onProjectionChange = { [weak self] in self?.refreshNowPlayingIdentity() }
    presentation.observeBookmarks(bookmarkStore) { [weak self] bookmark in
      await self?.queue.reconcileQueueWithRetainedIdentityIfNeeded(bookmark)
    }
    observeRuntimeSources(queueReading)
  }

  internal func observeRuntimeSources(_ queueReading: any ListeningQueueReading) {
    presentation.observeSubscriptions(nativePodcastSubscriptions)
    queue.observeFront(queueReading)
  }

  deinit {
    recoveryTask?.cancel()
    stalledRecoveryTask?.cancel()
    startOperationTail?.cancel()
  }

  /// In-flight preparation for a retained-item skip tap. Repeated taps coalesce into one
  /// preparation and one seek: further taps for the same not-yet-active item trigger no second
  /// `start`, each folds its offset into `pendingRetainedSkipOffset`, and only the original
  /// preparation applies the total, once, when `start` resolves.
  ///
  /// A tap as preparation finishes is not a race: these mutate only on `@MainActor` and nothing
  /// between `start` resolving and the seek (`performRetainedSkipPreparation`) awaits, so a tap
  /// sees the task in flight (and joins) or cleared (and starts afresh).
  @ObservationIgnored internal var retainedSkipPreparationTask: Task<Void, Never>?
  internal var retainedSkipPreparationItemID: String?
  internal var retainedSkipPreparationEpisodeID: String?
  internal var pendingRetainedSkipOffset: Double = 0
}
