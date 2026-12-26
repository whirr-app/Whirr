import AVFoundation
import PlayerCore

/// Owns `AVQueuePlayerAudioEngine`'s periodic position observer and its skip-range boundary
/// observer: their tokens, the cadence the periodic one runs at, and the gates a tick passes before
/// it becomes a `positionUpdated` event. The engine reads nothing back but `cadence`.
@MainActor
final class EnginePositionObserver {
  /// What the observer reads from the engine, as closures so it holds no reference to it. The
  /// engine's closures capture it weakly: an engine that has gone reads as "not playing".
  struct Context {
    /// The transport intent most recently sent to AVPlayer (`handlePeriodicTime`'s first gate).
    let isPlaybackRequested: () -> Bool
    /// Whether an item is loaded.
    let hasCurrentItem: () -> Bool
    /// The generation whose seek has not yet been confirmed.
    let pendingPositioningGeneration: () -> Int?
    let currentGeneration: () -> Int
    /// The item-clock time that wait's seek is heading for.
    let pendingPositioningTarget: () -> Double?
    /// The item-clock time that seek is leaving, or `nil` in a fresh item.
    let pendingPositioningOrigin: () -> Double?
    /// Ends the wait for `generation` because a tick has read at its target.
    let positioningLanded: (Int) -> Void
    /// The map the current item's composition was cut by. Item clocks run in played time, and
    /// everything the observer reports or arms is source time.
    let trim: () -> PlayerTrimMap?
    /// The engine's `emit`, so the DEBUG trace and the event stream stay in one place.
    let emit: (AudioEngineEvent) -> Void
  }

  private let queuePlayer: AudioQueuePlayerControlling
  private let foregroundPositionInterval: CMTime
  private let backgroundPositionInterval: CMTime
  private let context: Context

  private var timeObserverToken: Any?
  /// The skip-range boundary (`setBoundary`), armed for one generation's item.
  private var boundaryObserverToken: Any?
  /// The cadence the currently installed observer runs at. Owned here rather than read from a
  /// scene-phase source because `PlayerCore` has no notion of scene phase and this adapter has no
  /// SwiftUI: `PlaybackHardware.handleScenePhase` pushes changes in.
  private(set) var cadence: AVQueuePlayerAudioEngine.PositionCadence = .foreground
  /// The item-clock time the current item was last known to be at: its last reported tick, or
  /// where its last seek landed.
  private(set) var lastKnownClock: Double?

  init(
    queuePlayer: AudioQueuePlayerControlling,
    foregroundPositionInterval: CMTime,
    backgroundPositionInterval: CMTime,
    context: Context
  ) {
    self.queuePlayer = queuePlayer
    self.foregroundPositionInterval = foregroundPositionInterval
    self.backgroundPositionInterval = backgroundPositionInterval
    self.context = context
  }

  /// Switches the periodic observer between cadences. A change while nothing is observing is just
  /// recorded (the next `startPositionObservationIfNeeded` picks it up), so a scene-phase change
  /// with no playback loaded never installs an observer of its own.
  func setPositionCadence(_ newCadence: AVQueuePlayerAudioEngine.PositionCadence) {
    guard newCadence != cadence else { return }
    cadence = newCadence
    guard timeObserverToken != nil else { return }
    stopPositionObservation()
    startPositionObservationIfNeeded()
  }

  private var currentPositionInterval: CMTime {
    switch cadence {
    case .foreground: foregroundPositionInterval
    case .background: backgroundPositionInterval
    }
  }

  func startPositionObservationIfNeeded() {
    guard timeObserverToken == nil else { return }
    timeObserverToken = queuePlayer.addPeriodicTimeObserver(forInterval: currentPositionInterval) {
      [weak self] time in
      self?.handlePeriodicTime(time)
    }
  }

  func stopPositionObservation() {
    guard let token = timeObserverToken else { return }
    queuePlayer.removeTimeObserver(token)
    timeObserverToken = nil
  }

  /// A boundary is track-local and belongs to the generation it was armed under. `AVQueuePlayer`
  /// keeps a boundary observer across an auto-advance, so a crossing reported for a later
  /// generation's item is dropped; `PlayerReducer` arms again after every load and seek.
  func setBoundary(atLocalOffset offset: Double?) {
    removeBoundaryObserver()
    guard let offset, offset.isFinite, offset >= 0, context.hasCurrentItem() else { return }
    let generation = context.currentGeneration()
    let playedOffset = context.trim()?.playedTime(forSource: offset) ?? offset
    boundaryObserverToken = queuePlayer.addBoundaryTimeObserver(
      forTimes: [AVQueuePlayerAudioEngine.seekTime(seconds: playedOffset)]
    ) {
      [weak self] time in
      guard let self, generation == self.context.currentGeneration() else { return }
      // The same gates as a periodic tick: nothing while paused or before the load's seek lands.
      self.handlePeriodicTime(time)
    }
  }

  func removeBoundaryObserver() {
    guard let token = boundaryObserverToken else { return }
    queuePlayer.removeTimeObserver(token)
    boundaryObserverToken = nil
  }

  /// How far a tick may read from a positioning target and still count as its landing: a little
  /// before (the seek's own rounding), and up to a slow foreground or background cadence after.
  static let positioningLandingWindow: ClosedRange<Double> = -0.5...15
  /// How far past the place a move back is leaving a tick may read and still be the old audio.
  /// Bounded, because a completion that never arrives must not freeze the playhead.
  static let departingAudioWindow = 5.0

  /// A fresh item's clock has nothing to do with the last one's.
  func forgetClock() { lastKnownClock = nil }

  func seekLanded(at clock: Double) { lastKnownClock = clock }

  private func handlePeriodicTime(_ time: CMTime) {
    guard time.isValid, !time.isIndefinite else { return }
    if let reason = withheldReason(at: time) {
      noteWithheld(reason, at: time)
      return
    }
    noteReported()
    lastKnownClock = time.seconds
    let sourceOffset = context.trim()?.sourceTime(forPlayed: time.seconds) ?? time.seconds
    context.emit(
      .positionUpdated(generation: context.currentGeneration(), localOffset: sourceOffset))
  }

  /// The gate a tick fails, if any. A tick that ends a positioning wait (see
  /// `positioningLandingWindow`) passes.
  private func withheldReason(at time: CMTime) -> PlaybackEngineLog.WithheldReason? {
    guard context.isPlaybackRequested() else { return .notRequested }
    guard context.hasCurrentItem() else { return .noItem }
    // Until this load's own seek lands, every tick carries the fresh item's clock rather than the
    // position the listener is resuming from. Reporting it would move the playhead to the start of
    // the book for as long as the seek takes (on a cold Resume the progress bar would withdraw,
    // the play capsule would jump, and a position of zero would go to sync as progress).
    guard context.pendingPositioningGeneration() == context.currentGeneration() else { return nil }
    // A tick at the target is the landing, whether or not the seek's completion ever arrives.
    guard let target = context.pendingPositioningTarget(),
      Self.positioningLandingWindow.contains(time.seconds - target)
    else { return .positioning }
    // A skip back of a few seconds leaves the old clock inside the window. Taken as the landing, it
    // would put the playhead back, and a second skip would start from there.
    if let origin = context.pendingPositioningOrigin(), origin > target,
      // A clock can read a hair short of the place a seek landed.
      (origin - min(0.5, (origin - target) / 2)..<origin + Self.departingAudioWindow).contains(time.seconds)
    {
      return .positioning
    }
    PlaybackEngineLog.positioningLanded(generation: context.currentGeneration(), playerTime: time.seconds)
    context.positioningLanded(context.currentGeneration())
    return nil
  }

  // MARK: - Withheld-tick logging

  /// How long ticks may be withheld while the player is audibly running before it is logged.
  static let withheldLogThreshold: Double = 10

  /// The current run of withheld ticks while the player's rate is non-zero: a playhead that is not
  /// moving while audio plays. Paused ticks are expected and not counted.
  private var withheldRun: (since: Double, logged: Bool)?

  private func noteWithheld(_ reason: PlaybackEngineLog.WithheldReason, at time: CMTime) {
    guard queuePlayer.rate != 0 else {
      withheldRun = nil
      return
    }
    let now = ProcessInfo.processInfo.systemUptime
    guard let run = withheldRun else {
      withheldRun = (now, false)
      return
    }
    guard run.logged == false, now - run.since >= Self.withheldLogThreshold else { return }
    withheldRun = (run.since, true)
    PlaybackEngineLog.ticksWithheld(
      reason, generation: context.currentGeneration(), seconds: now - run.since, playerTime: time.seconds)
  }

  private func noteReported() {
    if let run = withheldRun, run.logged {
      PlaybackEngineLog.ticksResumed(
        generation: context.currentGeneration(), afterSeconds: ProcessInfo.processInfo.systemUptime - run.since)
    }
    withheldRun = nil
  }
}
