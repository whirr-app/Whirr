import Observation

/// The real `PlaybackControlling` conformance (ARCHITECTURE.md §4). A thin `@MainActor` shell,
/// not an actor, around the pure `PlayerReducer`: it reads the injected clock, feeds intents and
/// engine events into the reducer, and carries out the returned effects against `AudioEngine`.
/// State-machine and listening-delta behaviour lives in `PlayerReducer`.
///
/// `PlaybackControlling` is `Sendable` (so `AppDependencies` can hold it) but not `@MainActor`, so
/// its requirements are nonisolated. This type is only used from the main actor (AppModel and
/// `AudioEngine` are `@MainActor`), so conforming members bridge with `MainActor.assumeIsolated`
/// instead of making the boundary `async`.
@MainActor
@Observable
public final class PlayerController: PlaybackControlling {
  /// A stream may legitimately buffer for over ten seconds with
  /// `automaticallyWaitsToMinimizeStalling`, so the deadline leaves room for a poor connection
  /// while still ending a dead stream.
  public static let stallTimeout: Double = 20
  /// Deadline for AVFoundation preparation of a streamed item, including after a seek. A starting
  /// value, not a measured one, and tunable separately from `stallTimeout`.
  public static let preparationTimeout: Double = 20
  /// How often the controller steps the reducer itself while audio plays. The sleep timer counts
  /// only on steps, and engine ticks are the usual ones, so an engine that goes quiet would
  /// otherwise freeze the timer along with the playhead.
  public static let heartbeatInterval: Double = 5
  /// How long `.playing` may pass without any engine event before the engine is asked to play
  /// again. Five background ticks (`AVQueuePlayerAudioEngine.backgroundPositionInterval`).
  public static let engineSilenceLimit: Double = 10
  /// How long a silent engine is given to answer one request to play before it is asked again.
  public static let playReassertInterval: Double = 60

  nonisolated public var state: PlayerState {
    MainActor.assumeIsolated { observedState }
  }

  /// Read by the expanded player's native menus instead of `state`. Published only when rate,
  /// timer structure, or loaded-item availability changes.
  nonisolated public var quickActions: PlayerQuickActionsState {
    MainActor.assumeIsolated { observedQuickActions }
  }

  /// Full timer values are published separately so a countdown label can follow its remaining
  /// seconds without making the menu structure depend on the playback tick.
  nonisolated public var quickActionsSleepTimer: SleepTimerState {
    MainActor.assumeIsolated { observedQuickActionsSleepTimer }
  }

  /// Tracked apart from `state`, which carries the playhead. Every play/pause affordance renders
  /// this, and reading it from `state` would invalidate them all twice a second. A presented
  /// context menu rebuilding at that rate re-renders its blurred backdrop, visibly pulsing.
  nonisolated public var isPlaybackIntended: Bool {
    MainActor.assumeIsolated { observedPlaybackIntent }
  }
  nonisolated public var sleepTimerTurnOffCount: Int {
    MainActor.assumeIsolated { turnOffCount }
  }

  /// Observed: the expanded player's ended strip and the Live Activity follow it.
  nonisolated public var sleepTimerEnding: SleepTimerEnding? {
    MainActor.assumeIsolated { observedSleepTimerEnding }
  }
  nonisolated public let progressEvents: AsyncStream<PlaybackProgressEvent>

  /// Outside Observation: the reducer holds the whole state machine, so tracking it would make
  /// every reader of anything derived from it depend on every mutation. The projected properties
  /// above are the observable surface, published from `perform` at their own rates.
  @ObservationIgnored private(set) var reducer: PlayerReducer
  // Track only intervals requested by the controls. A position tick should redraw them only
  // when the next tap changes meaning.
  @Observable fileprivate final class SkipPreview {
    var skipsAd = false
  }
  @ObservationIgnored private var skipPreviews: [Int: SkipPreview] = [:]

  public func skipsAd(forwardSeconds: Int) -> Bool {
    if let preview = skipPreviews[forwardSeconds] { return preview.skipsAd }
    let preview = SkipPreview()
    preview.skipsAd = reducer.adForSkip(by: Double(forwardSeconds)) != nil
    skipPreviews[forwardSeconds] = preview
    return preview.skipsAd
  }

  private var observedState: PlayerState
  private var observedQuickActions: PlayerQuickActionsState
  private var observedQuickActionsSleepTimer: SleepTimerState
  private var observedPlaybackIntent: Bool
  private var observedSleepTimerEnding: SleepTimerEnding?
  private let engine: any AudioEngine
  private let clock: any PlaybackClock
  private let preferences: any PlaybackPreferences
  private let authorizationRenewer: (any StreamAuthorizationRenewing)?
  private let stallScheduler: (any PlayerStallScheduling)?
  /// Scopes deadlines independently of the reducer's playback generation: one generation can
  /// buffer, recover, and buffer again while an old deadline is still racing in.
  private var stallToken = 0
  /// One renewal per playback attempt (`StreamAuthorizationRenewing`). Cleared by `.ready` (the
  /// next authentication failure is then a new attempt) and by an external `.load`/`.retry`,
  /// never by the automatic reload this flag gates.
  private var didAttemptAuthorizationRenewal = false
  /// Outside the reducer because it is measured on `clock.continuousNow()`, which the reducer
  /// never sees, and must outlive a `load` that drops the reducer's timer.
  @ObservationIgnored private var sleepTimerResumeGrace = SleepTimerResumeGrace()
  /// A clock-time timer's deadline, as a `clock.continuousNow()` reading, for the same reason:
  /// it must count time the device spends asleep. Cleared once the reducer's timer is not one.
  @ObservationIgnored private var sleepTimerDeadline: Double?
  /// Read at each play, never observed.
  @ObservationIgnored private var turnOffCount = 0
  private let progressContinuation: AsyncStream<PlaybackProgressEvent>.Continuation
  @ObservationIgnored private var listenerTask: Task<Void, Never>?
  @ObservationIgnored private var timeoutListenerTask: Task<Void, Never>?
  private let heartbeatScheduler: (any PlayerStallScheduling)?
  @ObservationIgnored private var heartbeatListenerTask: Task<Void, Never>?
  /// Scopes beats as `stallToken` scopes deadlines: a beat armed before a pause is inert after it.
  @ObservationIgnored private var heartbeatToken = 0
  @ObservationIgnored private var isHeartbeatArmed = false
  /// `clock.now()` readings: when `.playing` began, the last engine event, and the last time a
  /// silent engine was asked to play.
  @ObservationIgnored private var playingSince: Double?
  @ObservationIgnored private var lastEngineEventAt: Double?
  @ObservationIgnored private var lastPlayReassertAt: Double?

  /// `preferences` defaults to `NoOpPlaybackPreferences`. The saved rate is read once at
  /// construction; smart-rewind policy is read at each play/toggle boundary so Settings changes
  /// apply without relaunch. Rate changes are persisted by the App-owned coordinator.
  /// Without an `authorizationRenewer` an authentication failure stays failed. Without a
  /// `stallScheduler` there is no stall deadline. A `heartbeatScheduler` is a second scheduler
  /// of the same kind, used for the beat while playing (`heartbeatInterval`); without one the
  /// sleep timer counts on engine events alone.
  public init(
    engine: any AudioEngine, clock: any PlaybackClock,
    preferences: any PlaybackPreferences = NoOpPlaybackPreferences(),
    authorizationRenewer: (any StreamAuthorizationRenewing)? = nil,
    stallScheduler: (any PlayerStallScheduling)? = nil,
    heartbeatScheduler: (any PlayerStallScheduling)? = nil
  ) {
    self.engine = engine
    self.clock = clock
    self.preferences = preferences
    self.authorizationRenewer = authorizationRenewer
    self.stallScheduler = stallScheduler
    self.heartbeatScheduler = heartbeatScheduler
    let initialReducer = PlayerReducer(now: clock.now())
    self.reducer = initialReducer
    self.observedState = initialReducer.state
    self.observedQuickActions = PlayerQuickActionsState(state: initialReducer.state)
    self.observedQuickActionsSleepTimer = initialReducer.state.sleepTimer
    self.observedPlaybackIntent = initialReducer.state.isPlaybackIntended
    var continuation: AsyncStream<PlaybackProgressEvent>.Continuation!
    self.progressEvents = AsyncStream { continuation = $0 }
    self.progressContinuation = continuation

    // Relaunch restore: the saved global rate becomes the reducer's starting rate, visible in
    // `state` before any `.load`. Goes through the reducer, not `send`, so construction never
    // turns a restore into a mutation.
    if let restoredRate = preferences.loadRate() {
      perform(reducer.handle(.setRate(restoredRate), now: clock.now()))
    }

    let events = engine.events
    listenerTask = Task { [weak self] in
      for await event in events {
        self?.apply(engineEvent: event)
      }
    }

    if let stallScheduler {
      let timeouts = stallScheduler.timeouts
      timeoutListenerTask = Task { [weak self] in
        for await token in timeouts {
          self?.apply(stallTimeoutToken: token)
        }
      }
    }

    if let heartbeatScheduler {
      let beats = heartbeatScheduler.timeouts
      heartbeatListenerTask = Task { [weak self] in
        for await token in beats {
          self?.apply(heartbeatToken: token)
        }
      }
    }
  }

  deinit {
    listenerTask?.cancel()
    timeoutListenerTask?.cancel()
    heartbeatListenerTask?.cancel()
  }

  nonisolated public func send(_ intent: PlayerIntent) {
    MainActor.assumeIsolated {
      // A caller asking for this item again is a fresh attempt, so it re-arms the single
      // automatic renewal. The automatic reload does not come through here.
      switch intent {
      case .load, .retry: didAttemptAuthorizationRenewal = false
      default: break
      }
      apply(intent: intent)
    }
  }

  private func apply(intent: PlayerIntent) {
    syncClockSleepTimer()
    let wasPlaybackIntended = reducer.state.isPlaybackIntended
    switch intent {
    case .play, .toggle:
      // Read at the intent boundary so a Settings change applies on the next resume.
      reducer.isSmartRewindEnabled = preferences.loadSmartRewindEnabled()
    case .setSleepTimer(.untilClockTime(let seconds)):
      sleepTimerDeadline = clock.continuousNow() + seconds
      setSleepTimerEnding(nil)
      // The time of day will have passed by any resume, so a restart gets the length it had.
      sleepTimerResumeGrace.timerChosen(.custom(seconds: seconds))
    case .setSleepTimer(let duration):
      sleepTimerResumeGrace.timerChosen(duration)
      if duration == .off { turnOffCount += 1 }
      setSleepTimerEnding(nil)
    case .extendSleepTimer(let seconds):
      if let deadline = sleepTimerDeadline, seconds.isFinite, seconds > 0 {
        sleepTimerDeadline = deadline + seconds
      }
    default:
      break
    }
    perform(reducer.handle(intent, now: clock.now()))
    if wasPlaybackIntended == false, reducer.state.isPlaybackIntended {
      restartSleepTimerIfResumedInsideGrace()
      setSleepTimerEnding(nil)
    }
  }

  /// Written only on a change, so an observer of the ending does not wake on every intent.
  private func setSleepTimerEnding(_ ending: SleepTimerEnding?) {
    if observedSleepTimerEnding != ending { observedSleepTimerEnding = ending }
  }

  /// A resume shortly after a sleep timer stopped playback starts that timer again. Only a resume
  /// counts (intent going from paused to playing), and only while no timer is running, so a timer
  /// the listener has since chosen is never replaced.
  private func restartSleepTimerIfResumedInsideGrace() {
    guard reducer.state.sleepTimer.mode == .off else { return }
    guard
      let choice = sleepTimerResumeGrace.takeRestorableChoice(
        at: clock.continuousNow(), window: preferences.loadSleepTimerResumeGraceSeconds())
    else { return }
    sleepTimerResumeGrace.timerChosen(choice)
    perform(reducer.restartSleepTimerOnResume(choice, now: clock.now()))
  }

  /// Brings a clock-time timer's remainder up to date before a step reads it. Nothing steps the
  /// reducer while paused, so this is also where a deadline that passed meanwhile is noticed.
  private func syncClockSleepTimer() {
    guard let deadline = sleepTimerDeadline else { return }
    let remaining = deadline - clock.continuousNow()
    perform(reducer.syncClockSleepTimer(remainingSeconds: remaining, now: clock.now()))
  }

  private func apply(engineEvent: AudioEngineEvent) {
    if case .ready = engineEvent {
      didAttemptAuthorizationRenewal = false
    }
    lastEngineEventAt = clock.now()
    syncClockSleepTimer()
    perform(reducer.handle(engineEvent, now: clock.now()))
    if case .failed(_, let failure) = engineEvent {
      renewAuthorizationAndReloadIfNeeded(after: failure)
      reloadAfterMediaServicesResetIfNeeded(after: failure)
    }
  }

  /// The reset killed the player, not the resource, so reloading is always the right answer and the
  /// listener has nothing to decide. The reducer keeps the play intent through `.failed`, so the
  /// reload resumes playback only if it was playing.
  private func reloadAfterMediaServicesResetIfNeeded(after failure: AudioEngineFailure) {
    guard failure.isMediaServicesReset else { return }
    guard case .failed(let current) = reducer.state.phase, current == failure else { return }
    apply(intent: .retry)
  }

  private func apply(stallTimeoutToken token: Int) {
    // A deadline from a previous waiting window must not stall a later healthy one. The reducer
    // also checks its phase so a timeout racing a cancellation is inert.
    guard token == stallToken else { return }
    syncClockSleepTimer()
    perform(reducer.handleStallTimeout(now: clock.now()))
  }

  /// Arms one beat on entering `.playing` and drops it on leaving. A beat re-arms itself after it
  /// is handled, so engine ticks do not churn the scheduler.
  private func updateHeartbeat() {
    guard let heartbeatScheduler else { return }
    let isPlaying = reducer.state.phase == .playing
    if isPlaying, playingSince == nil { playingSince = clock.now() }
    if isPlaying == false { playingSince = nil }
    if isPlaying, isHeartbeatArmed == false {
      heartbeatToken += 1
      isHeartbeatArmed = true
      heartbeatScheduler.schedule(after: Self.heartbeatInterval, token: heartbeatToken)
    } else if isPlaying == false, isHeartbeatArmed {
      heartbeatToken += 1
      isHeartbeatArmed = false
      heartbeatScheduler.cancel()
    }
  }

  private func apply(heartbeatToken token: Int) {
    guard token == heartbeatToken, isHeartbeatArmed else { return }
    isHeartbeatArmed = false
    syncClockSleepTimer()
    let now = clock.now()
    perform(reducer.handleHeartbeat(now: now, reassertingPlay: shouldReassertPlay(now: now)))
  }

  /// Whether the engine has been silent long enough, while playing, to be asked to play again: no
  /// event for `engineSilenceLimit`, and no unanswered request in the last `playReassertInterval`.
  /// The request is what a listener's pause and play did on the night this was written for.
  private func shouldReassertPlay(now: Double) -> Bool {
    guard let playingSince else { return false }
    let lastHeard = max(lastEngineEventAt ?? playingSince, playingSince)
    guard now - lastHeard >= Self.engineSilenceLimit else { return false }
    if let asked = lastPlayReassertAt, asked >= lastHeard, now - asked < Self.playReassertInterval {
      return false
    }
    lastPlayReassertAt = now
    return true
  }

  /// A streamed asset rejected as unauthenticated fails inside AVFoundation, so it never reaches
  /// the transport's own reactive refresh or recovery latch, and every retry replays the same
  /// stale credential. Renews once, then reloads. A failed renewal leaves the item failed, since
  /// its transport has by then raised recovery through the ordinary path.
  private func renewAuthorizationAndReloadIfNeeded(after failure: AudioEngineFailure) {
    guard failure.isAuthenticationFailure, let authorizationRenewer else { return }
    // Only act on a failure the reducer adopted: an event from a generation a later `load` has
    // displaced is stale, and reloading on it would resurrect a dead item.
    guard case .failed(let current) = reducer.state.phase, current == failure else { return }
    guard didAttemptAuthorizationRenewal == false else { return }
    didAttemptAuthorizationRenewal = true

    Task { @MainActor [weak self] in
      guard await authorizationRenewer.renewStreamAuthorizationAndReconfigure() else { return }
      // Not `send`: the automatic path must not re-arm its own one-attempt guard.
      self?.apply(intent: .retry)
    }
  }

  private func perform(_ result: PlayerStepResult) {
    if result.progressEvents.contains(where: { $0.sleepTimerExpiry == .expired }) {
      let now = clock.continuousNow()
      sleepTimerResumeGrace.timerExpired(at: now)
      setSleepTimerEnding(sleepTimerResumeGrace.choice.map { SleepTimerEnding(choice: $0, endedAt: now) })
    }
    if reducer.state.sleepTimer.stopsAtClockTime == false {
      sleepTimerDeadline = nil
    }
    let wasAwaitingAudioPhase = awaitingAudioPhase
    publishReducerState()
    updateStallDeadline(wasAwaitingAudioPhase: wasAwaitingAudioPhase)
    updateHeartbeat()
    for effect in result.effects { carryOut(effect) }
    for event in result.progressEvents { progressContinuation.yield(event) }
  }

  /// The condition a deadline measures: a streamed item the listener has asked to hear while it
  /// is preparing, buffering, or seeking. Paused waiting is not a stall, and a complete local
  /// download can never be one.
  private var awaitingAudioPhase: PlayerPhase? {
    guard observedState.isPlaybackIntended, observedState.item?.isStreaming == true else { return nil }
    switch observedState.phase {
    case .preparing, .buffering, .seeking:
      return observedState.phase
    default:
      return nil
    }
  }

  /// Derives the single deadline from the edges of the phase condition rather than enumerating
  /// reducer handlers, so every cancellation path follows: ready, stop, load, failure, pause and
  /// generation changes all leave the covered phases. The scheduler replaces the deadline when a
  /// waiting phase changes; a position tick in the same phase leaves it untouched.
  private func updateStallDeadline(wasAwaitingAudioPhase: PlayerPhase?) {
    guard let stallScheduler, wasAwaitingAudioPhase != awaitingAudioPhase else { return }

    if let currentPhase = awaitingAudioPhase {
      stallToken += 1
      let timeout = currentPhase == .buffering ? Self.stallTimeout : Self.preparationTimeout
      stallScheduler.schedule(after: timeout, token: stallToken)
    } else {
      stallScheduler.cancel()
    }
  }

  /// Where the reducer's state becomes observable. `observedState` is written every step for
  /// position-driven surfaces; the narrower projections are assigned only when their visible
  /// values differ, so a position tick leaves intent and menu structure untouched. The reducer
  /// can't give that granularity itself: it isn't `Equatable`, so tracking it notified everyone
  /// every step.
  private func publishReducerState() {
    let latest = reducer.state
    observedState = latest
    for (seconds, preview) in skipPreviews {
      let skipsAd = reducer.adForSkip(by: Double(seconds)) != nil
      if preview.skipsAd != skipsAd { preview.skipsAd = skipsAd }
    }
    let latestQuickActions = PlayerQuickActionsState(state: latest)
    if observedQuickActions != latestQuickActions {
      observedQuickActions = latestQuickActions
    }
    if observedQuickActionsSleepTimer != latest.sleepTimer {
      observedQuickActionsSleepTimer = latest.sleepTimer
    }
    if observedPlaybackIntent != latest.isPlaybackIntended {
      observedPlaybackIntent = latest.isPlaybackIntended
    }
  }

  private func carryOut(_ effect: PlayerEffect) {
    switch effect {
    case .loadEngine(let track, let localOffset, let rate, let generation, let trim):
      engine.load(track: track, localOffset: localOffset, rate: rate, generation: generation, trim: trim)
    case .positionAfterIntro(let offset, let generation):
      engine.positionAfterIntro(at: offset) { [weak self] landed in
        Task { @MainActor [weak self] in
          guard let self else { return }
          let result = self.reducer.introPositioned(
            generation: generation, landed: landed, now: self.clock.now())
          self.perform(result)
        }
      }
    case .seekEngine(let localOffset):
      engine.seek(toLocalOffset: localOffset)
    case .play:
      engine.play()
    case .resumeIfRunning:
      engine.resumeIfRunning()
    case .pause:
      engine.pause()
    case .stop:
      engine.stop()
    case .setRate(let rate):
      engine.setRate(rate)
    case .setVolume(let volume):
      engine.setVolume(volume)
    case .setBoundary(let localOffset):
      engine.setBoundary(atLocalOffset: localOffset)
    }
  }
}
