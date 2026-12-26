@testable import PlayerCore

/// Something the listener, the system or the network does. Every event is safe in any state and does
/// nothing where it makes no sense, so the shrinker can drop any other.
enum PlayerEvent: Sendable, Equatable {
  /// Play on a title, by its number in `SimulatedTitle.all`.
  case start(Int, at: Int)
  /// A chapter button on a title that is not loaded: it opens there, paused.
  case openPaused(Int, at: Int)
  case play, pause, toggle, stop, retry
  case seek(to: Int)
  case skip(by: Int)
  case nextChapter, previousChapter
  case speed(percent: Int)
  case wait(milliseconds: Int)
  case background, foreground
  /// The main thread is busy: what the engine says waits, and a tap can overtake it.
  case hitch(milliseconds: Int)
  case networkLost, networkBack
  /// The server refuses the stream, and the renewed credential is accepted or not.
  case refuseStream(renews: Bool)
  case engineFails
  case mediaServicesReset
  /// The playing stream's download completes and takes over.
  case downloadFinishes

  case sleepIn(seconds: Int)
  case sleepAtClock(seconds: Int)
  case sleepAfterChapters(Int)
  case sleepAtEnd
  case extendSleep(seconds: Int)
  case cancelSleep

  case interruptionBegins
  case interruptionEnds(resume: Bool)
  case outputLost

  /// Plays the last skipped ad after all.
  case undoSkip
  case trimSilences(Bool)
  case stopAtChapterEnd(Bool)

  /// The network comes back and everything has time to finish. The settling rules are checked.
  case settle

  /// The number a shrink may reduce.
  var amount: Int? {
    switch self {
    case .start(_, let amount), .openPaused(_, let amount), .seek(let amount), .wait(let amount),
      .hitch(let amount):
      amount
    case .sleepIn(let seconds), .sleepAtClock(let seconds), .extendSleep(let seconds): seconds
    case .skip(let delta): abs(delta)
    default: nil
    }
  }

  func withAmount(_ amount: Int) -> PlayerEvent {
    switch self {
    case .start(let title, _): .start(title, at: amount)
    case .openPaused(let title, _): .openPaused(title, at: amount)
    case .seek: .seek(to: amount)
    case .wait: .wait(milliseconds: amount)
    case .hitch: .hitch(milliseconds: amount)
    case .sleepIn: .sleepIn(seconds: amount)
    case .sleepAtClock: .sleepAtClock(seconds: amount)
    case .extendSleep: .extendSleep(seconds: amount)
    case .skip(let delta): .skip(by: delta < 0 ? -amount : amount)
    default: self
    }
  }
}

/// A history and the settings it runs under.
struct PlayerScenario: Sendable, Equatable {
  /// When the player learns something about an episode: with the load, or this long after.
  enum Arrival: Sendable, Equatable {
    case never
    case withLoad
    case after(seconds: Int)
  }

  var isStreamed = false
  /// The next title plays when one ends.
  var advances = false
  var smartRewind = true
  /// Starting again within five minutes of a sleep timer restarts it.
  var restartsSleepTimer = false
  /// Ads are only found in downloads.
  var ads = Arrival.never
  /// So are pauses.
  var trim = Arrival.never
  /// Whether the cut file was ready when its map was.
  var isTrimPrepared = true
  var intro = 0
  var outro = 0
  var events: [PlayerEvent]

  /// The Swift that builds it, for a regression test.
  var source: String {
    let plain = PlayerScenario(events: [])
    var fields: [String] = []
    if isStreamed { fields.append("isStreamed: true") }
    if advances { fields.append("advances: true") }
    if smartRewind != plain.smartRewind { fields.append("smartRewind: false") }
    if restartsSleepTimer { fields.append("restartsSleepTimer: true") }
    if ads != plain.ads { fields.append("ads: .\(ads)") }
    if trim != plain.trim { fields.append("trim: .\(trim)") }
    if isTrimPrepared == false { fields.append("isTrimPrepared: false") }
    if intro > 0 { fields.append("intro: \(intro)") }
    if outro > 0 { fields.append("outro: \(outro)") }
    fields.append("events: [" + events.map { ".\($0)" }.joined(separator: ", ") + "]")
    return "PlayerScenario(\(fields.joined(separator: ", ")))"
  }
}
