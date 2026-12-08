/// Sleep timer values. No Apple API exists for this, so it is PlayerCore's own logic, driven by
/// `PlaybackClock` and the state machine's pause handling. Local playback preference: never
/// persisted or synced to ABS.

/// What the caller asked for when setting or replacing the sleep timer. `.off` cancels whatever is
/// running. Every other choice replaces any active timer, so only one is ever active. `.endOfItem`
/// is distinct from `.endOfChapter` at the intent boundary even though both reduce to an absolute
/// position: podcast UI promises the end of the episode, even when chapter metadata exists.
public enum SleepTimerDuration: Sendable, Equatable {
  case off
  case fifteenMinutes
  case thirtyMinutes
  case fortyFiveMinutes
  case sixtyMinutes
  case custom(seconds: Double)
  case endOfChapter
  /// Stop at the end of the `count`th chapter, counting the one playing as the first. A count of
  /// 1 is `endOfChapter`.
  case endOfChapters(count: Int)
  case endOfItem
  /// Stop at a time of day, `secondsFromNow` ahead when chosen. Unlike every other timed choice
  /// it keeps to the clock: time spent paused, or with the phone asleep, counts towards it
  /// (`PlayerController` holds the deadline). Passing it while paused cancels it.
  case untilClockTime(secondsFromNow: Double)

  /// Countdown length in seconds, or nil for the modes that are not time-based.
  var seconds: Double? {
    switch self {
    case .off, .endOfChapter, .endOfChapters, .endOfItem: return nil
    case .untilClockTime(let secondsFromNow): return secondsFromNow
    case .fifteenMinutes: return 15 * 60
    case .thirtyMinutes: return 30 * 60
    case .fortyFiveMinutes: return 45 * 60
    case .sixtyMinutes: return 60 * 60
    case .custom(let seconds): return seconds
    }
  }
}

/// The sleep timer's current shape. `countdown` decrements only while audio plays ("sleep in 15
/// minutes" is 15 minutes of listening), so a pause, call or stall freezes it. Nothing drives a
/// reducer step while paused, so wall-clock counting would run invisibly behind a frozen display.
/// `PlayerReducer` advances it on every step following a playing segment. `endOfChapter` carries
/// the absolute global position the chapter ends at, computed once when set; `PlayerReducer`
/// fires it by comparing against `state.globalPosition`.
public enum SleepTimerMode: Sendable, Equatable {
  case off
  case countdown(remainingSeconds: Double)
  case endOfChapter(atPosition: Double)
}

/// `PlayerState.sleepTimer`'s value: the mode plus an accessible, testable remaining-time
/// description. PlayerCore has no UI dependency, so this is a plain formatted `String` that UI can
/// render as-is or wrap.
public struct SleepTimerState: Sendable, Equatable {
  public var mode: SleepTimerMode

  /// What the running countdown was originally asked for, in seconds: the picked preset, not what
  /// is left, so the timer menu knows which choice is in force. Ticks rewrite `mode` and leave
  /// this alone, so the menu avoids per-second invalidation. nil when no countdown is running and
  /// once one has been extended (no longer an offered choice).
  public var configuredSeconds: Double?

  /// True when this timer was started again by a resume shortly after the previous one stopped
  /// playback (`SleepTimerResumeGrace`), not by the listener choosing it. Survives ticks, which
  /// rewrite only `mode`; extending or replacing the timer rebuilds the state and clears it.
  public var restartedOnResume: Bool

  /// The whole stretch a running countdown covers, in seconds: what it was set to plus anything
  /// added since. Unlike `configuredSeconds` it survives an extension, so a progress ring can show
  /// how much of the timer is left without the ring jumping back to full. nil for a boundary timer.
  public var spanSeconds: Double?

  /// True for a countdown to a time of day (`SleepTimerDuration.untilClockTime`): its remainder
  /// follows the clock, paused or not, so a surface can show it running while playback is paused.
  public var stopsAtClockTime: Bool

  /// How many chapters a chapter timer was set to cover (End of Chapter is 1), so the menu can
  /// mark the choice. nil for every other timer, End of Episode and End of Book included.
  public var chapterCount: Int?

  /// How many chapters a chapter timer has left to play, including the one playing; the reducer
  /// rewrites it as chapters end or the listener seeks. nil when not counting chapters.
  public var chaptersLeft: Int?

  public init(
    mode: SleepTimerMode, configuredSeconds: Double? = nil, restartedOnResume: Bool = false,
    spanSeconds: Double? = nil, stopsAtClockTime: Bool = false, chapterCount: Int? = nil,
    chaptersLeft: Int? = nil
  ) {
    self.mode = mode
    self.configuredSeconds = configuredSeconds
    self.restartedOnResume = restartedOnResume
    self.spanSeconds = spanSeconds ?? configuredSeconds
    self.stopsAtClockTime = stopsAtClockTime
    self.chapterCount = chapterCount
    self.chaptersLeft = chaptersLeft
  }

  /// How much of a countdown is left, from 1 when it starts to 0 when it fires; nil when no
  /// countdown with a known span is running.
  public var fractionRemaining: Double? {
    guard case .countdown(let remaining) = mode, let spanSeconds, spanSeconds > 0 else {
      return nil
    }
    return min(1, max(0, remaining / spanSeconds))
  }

  public static let off = SleepTimerState(mode: .off)

  /// nil when the timer is off; otherwise a human-readable, VoiceOver-friendly description of how
  /// much longer playback will continue. Spoken, not drawn: a control that already says "sleep
  /// timer" has no room to print the sentence (see `compactRemainingText`).
  public var accessibleRemainingText: String? {
    switch mode {
    case .off:
      return nil
    case .countdown:
      guard let clock = remainingClock else { return nil }
      return "\(clock) remaining"
    case .endOfChapter:
      guard let chaptersLeft, chaptersLeft > 1 else { return "Until end of chapter" }
      return "\(chaptersLeft) chapters remaining"
    }
  }

  /// nil when the timer is off; otherwise the shortest form that still says which timer is
  /// running. What a control under a moon glyph shows: the clock alone, since "remaining" is the
  /// only thing it could mean and the word costs a third of the label's width in a four-control
  /// row.
  public var compactRemainingText: String? {
    switch mode {
    case .off:
      return nil
    case .countdown:
      return remainingClock
    case .endOfChapter:
      // Not "End of chapter": the row gives each control roughly a clock's width, and the longer
      // phrase only fits by shrinking below the size its three siblings are drawn at.
      guard let chaptersLeft, chaptersLeft > 1 else { return "Chapter" }
      return "\(chaptersLeft) ch"
    }
  }

  private var remainingClock: String? {
    guard case .countdown(let remainingSeconds) = mode else { return nil }
    let clamped = max(0, remainingSeconds)
    let minutes = Int(clamped) / 60
    let seconds = Int(clamped) % 60
    let paddedSeconds = seconds < 10 ? "0\(seconds)" : "\(seconds)"
    return "\(minutes):\(paddedSeconds)"
  }
}

/// A sleep timer that stopped playback, kept until the listener plays again or chooses a timer, so
/// a surface can offer to start it again.
public struct SleepTimerEnding: Sendable, Equatable {
  /// What the listener had chosen, as `SleepTimerResumeGrace` remembers it: a clock-time timer
  /// comes back as its length.
  public let choice: SleepTimerDuration
  /// When it stopped playback, as a `PlaybackClock.continuousNow()` reading.
  public let endedAt: Double

  public init(choice: SleepTimerDuration, endedAt: Double) {
    self.choice = choice
    self.endedAt = endedAt
  }
}
