import AppIntents
import AppModel
import Foundation
import Observation
import PlayerCore

/// What one Focus filter delivery carries: its speed, its trim and its sleep timer.
/// Any may be absent; all absent is no Focus.
nonisolated struct FocusFilterValue: Sendable, Equatable {
  var speed: FocusSpeed?
  var trim: FocusTrim?
  /// The timer to start at each play while the Focus is on.
  var sleepTimer: FocusSleepTimer?

  init(speed: FocusSpeed? = nil, trim: FocusTrim? = nil, sleepTimer: FocusSleepTimer? = nil) {
    self.speed = speed
    self.trim = trim
    self.sleepTimer = sleepTimer
  }

  static let noFocus = FocusFilterValue()
}

/// The sleep timer a Focus starts.
nonisolated enum FocusSleepTimer: Sendable, Equatable {
  case countdown(seconds: Double)
  /// Resolved when it starts, since the Focus cannot know what will be playing.
  case endOfChapter

  /// What to start on `item`. End of Chapter stops an episode, which promises its own end, and a
  /// book without chapters at the end of the item.
  func duration(for item: PlayerItem?) -> SleepTimerDuration {
    switch self {
    case .countdown(let seconds):
      return .custom(seconds: seconds)
    case .endOfChapter:
      guard let item, item.episodeID == nil, item.chapters.chapters.isEmpty == false else {
        return .endOfItem
      }
      return .endOfChapter
    }
  }
}

/// The process-lifetime home of the Focus filter's speed and trim. The rate coordinator is rebuilt
/// on every login, logout and account rebuild, so this holds the Focus across them and each new
/// coordinator receives it at construction (`RootComposition`). Outside `PlaybackHardware` because
/// the filter's `perform()` must not build the engine or open the database. Also written to a
/// device-local `UserDefaults` key (not iCloud-synced), so a relaunch during a Focus starts at the
/// Focus speed before the launch reconcile; `UserDefaultsTrimSilencesPreferences` reads it too.
@MainActor
final class FocusPlaybackSpeedState {
  static let shared = FocusPlaybackSpeedState(defaults: .standard)

  /// Device-local on purpose: a Focus belongs to this device's state, and it must stay out of
  /// `ICloudSettingsSync.syncedKeys`.
  nonisolated static let storageKey = "com.remoteconcern.whirr.focusPlaybackSpeed"
  private nonisolated static let rateField = "rate"
  private nonisolated static let skipsField = "skipsTitlesWithOwnSpeed"
  private nonisolated static let trimField = "trimStrength"
  private nonisolated static let keepsTrimField = "keepsCustomTrim"
  private nonisolated static let sleepTimerField = "sleepTimerSeconds"
  private nonisolated static let endOfChapterField = "sleepTimerEndOfChapter"
  /// A Focus that turns trimming off; any other value is a `TrimStrength` raw value.
  private nonisolated static let trimOff = "off"

  private(set) var value: FocusFilterValue
  var focusSpeed: FocusSpeed? { value.speed }
  var focusTrim: FocusTrim? { value.trim }
  private let defaults: UserDefaults
  private weak var coordinator: PlaybackRateCoordinator?
  /// The process's one player, which a Focus sleep timer is started on. Not per account: it
  /// outlives every composition rebuild, as this holder does.
  private var player: (any PlaybackControlling)?
  /// The player's `sleepTimerTurnOffCount` when the Focus last started its timer; nil until it has
  /// started one since its sleep timer turned on. A higher count at a later play means the
  /// listener turned a timer off meanwhile, and the Focus leaves the timer off until it next turns
  /// on. In memory only: a relaunch forgets the Turn Off and the next play starts the timer.
  private var turnOffCountWhenStarted: Int?

  init(defaults: UserDefaults) {
    self.defaults = defaults
    value = Self.load(from: defaults)
  }

  /// Points the holder at the current account's coordinator. The coordinator already received
  /// `focusSpeed` through its initialiser; this is only so later deliveries reach it. Weak, so a
  /// superseded graph's coordinator is not kept alive.
  func bind(_ coordinator: PlaybackRateCoordinator) {
    self.coordinator = coordinator
  }

  /// One delivery, from the filter or from a reconcile. Stores it and applies it live. A sleep
  /// timer that is new to this delivery starts at once if audio is playing, so a Focus turning on
  /// mid-listen is heard; an unchanged one waits for the next play, so a foreground reconcile
  /// never restarts a timer the listener turned off.
  func deliver(_ next: FocusFilterValue) {
    let sleepTimerChanged = next.sleepTimer != value.sleepTimer
    store(next)
    if sleepTimerChanged { startSleepTimerIfDue() }
  }

  /// A different sleep timer is a Focus turning on, so it forgets any earlier Turn Off.
  private func store(_ next: FocusFilterValue) {
    if next.sleepTimer != value.sleepTimer { turnOffCountWhenStarted = nil }
    if next != value {
      value = next
      Self.store(next, in: defaults)
    }
    coordinator?.setFocusSpeed(next.speed)
  }

  /// Points the holder at the player a Focus sleep timer starts on.
  func attach(player: any PlaybackControlling) {
    self.player = player
    turnOffCountWhenStarted = nil
  }

  /// Playback intent turned on. Reads the current Focus, then starts its sleep timer. A failed
  /// read keeps the stored Focus, so the timer still starts.
  func playbackStarted(current: () async throws -> FocusFilterValue) async {
    if let next = try? await current() { store(next) }
    startSleepTimerIfDue()
  }

  /// Starts the Focus timer while audio is meant to be playing and no timer runs: one the
  /// listener chose, or one the resume grace restarted during this same play, is left alone, and
  /// so is a timer the listener turned off since the Focus last started one.
  private func startSleepTimerIfDue() {
    guard let sleepTimer = value.sleepTimer, let player, player.isPlaybackIntended,
      player.state.sleepTimer.mode == .off
    else { return }
    let turnOffCount = player.sleepTimerTurnOffCount
    if let turnOffCountWhenStarted, turnOffCount > turnOffCountWhenStarted { return }
    turnOffCountWhenStarted = turnOffCount
    player.send(.setSleepTimer(sleepTimer.duration(for: player.state.item)))
  }

  /// A Focus that changes while Whirr is suspended or closed is not delivered, but
  /// `.current` reports it. Read at launch, on foreground and at each play or resume.
  func reconcile(current: () async throws -> FocusFilterValue) async {
    // Not `try?`: that flattens "no Focus is on" into "the read failed", and the deactivation a
    // suspended Whirr missed would never be corrected.
    let next: FocusFilterValue
    do {
      next = try await current()
    } catch {
      return
    }
    deliver(next)
  }

  func reconcileWithFilter() async {
    await reconcile { try await PlaybackSpeedFocusFilter.current.focusValue }
  }

  /// Reconciles, and starts any Focus sleep timer, each time playback intent turns on, whatever
  /// started it: the app, the lock screen, CarPlay, the Watch or Siri. Playback can start without
  /// the app reaching the foreground, so the scene-phase reconcile alone would miss those.
  func reconcileOnEachPlay(of player: any PlaybackControlling) {
    attach(player: player)
    let isPlaybackIntended: @MainActor () -> Bool = { player.isPlaybackIntended }
    var wasIntended = isPlaybackIntended()
    observePlayback(isPlaybackIntended) { [weak self] isIntended in
      defer { wasIntended = isIntended }
      guard isIntended, !wasIntended, let self else { return }
      Task { await self.playbackStarted { try await PlaybackSpeedFocusFilter.current.focusValue } }
    }
  }

  private func observePlayback(
    _ isPlaybackIntended: @escaping @MainActor () -> Bool,
    onChange: @escaping @MainActor (Bool) -> Void
  ) {
    withObservationTracking {
      _ = isPlaybackIntended()
    } onChange: { [weak self] in
      // `onChange` fires before the new value lands, so read it on a later turn.
      Task { @MainActor [weak self] in
        guard let self else { return }
        onChange(isPlaybackIntended())
        self.observePlayback(isPlaybackIntended, onChange: onChange)
      }
    }
  }

  /// The Focus trim as last stored. Nonisolated, so the trim preferences can read it
  /// synchronously from any thread.
  nonisolated static func focusTrim(in defaults: UserDefaults) -> FocusTrim? {
    load(from: defaults).trim
  }

  private nonisolated static func load(from defaults: UserDefaults) -> FocusFilterValue {
    guard let stored = defaults.dictionary(forKey: storageKey) else { return .noFocus }
    let speed = (stored[rateField] as? Double).map {
      FocusSpeed(rate: $0, skipsTitlesWithOwnSpeed: stored[skipsField] as? Bool)
    }
    // An unknown strength, from a newer build, reads as no Focus trim rather than a guess.
    let keepsTrim = stored[keepsTrimField] as? Bool ?? false
    let trim = (stored[trimField] as? String).flatMap { raw -> FocusTrim? in
      if raw == trimOff { return FocusTrim(strength: nil, keepsShowSettings: keepsTrim) }
      return TrimStrength(rawValue: raw).map { FocusTrim(strength: $0, keepsShowSettings: keepsTrim) }
    }
    return FocusFilterValue(speed: speed, trim: trim, sleepTimer: loadSleepTimer(from: stored))
  }

  private nonisolated static func loadSleepTimer(from stored: [String: Any]) -> FocusSleepTimer? {
    if stored[endOfChapterField] as? Bool == true { return .endOfChapter }
    return (stored[sleepTimerField] as? Double).flatMap { $0 > 0 ? .countdown(seconds: $0) : nil }
  }

  private static func store(_ value: FocusFilterValue, in defaults: UserDefaults) {
    guard value != .noFocus else {
      defaults.removeObject(forKey: storageKey)
      return
    }
    var stored: [String: Any] = [:]
    if let speed = value.speed {
      stored[rateField] = speed.rate
      stored[skipsField] = speed.skipsTitlesWithOwnSpeed
    }
    if let trim = value.trim {
      stored[trimField] = trim.strength?.rawValue ?? trimOff
      stored[keepsTrimField] = trim.keepsShowSettings
    }
    switch value.sleepTimer {
    case .countdown(let seconds): stored[sleepTimerField] = seconds
    case .endOfChapter: stored[endOfChapterField] = true
    case nil: break
    }
    defaults.set(stored, forKey: storageKey)
  }
}
