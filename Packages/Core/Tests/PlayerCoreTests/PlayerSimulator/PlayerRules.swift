@testable import PlayerCore

enum PlayerRule: String, Sendable {
  case silenceIsKept = "PSIM-R1"
  case placeHolds = "PSIM-R2"
  case sleepTimersAreKept = "PSIM-R3"
  case listeningIsCountedOnce = "PSIM-R4"
  case oneEnding = "PSIM-R5"
  case oldEventsAreInert = "PSIM-R6"
  case itSettles = "PSIM-R7"
  /// Two runs of one history differed.
  case simulatorIsSound = "PSIM-R0"
}

struct PlayerFailure: Sendable, Equatable {
  let rule: PlayerRule
  let detail: String
}

/// What the listener last asked for and what they have heard since. It knows nothing of the
/// player's phases beyond which of them refuse a command, and never asks the player what should
/// happen next.
@MainActor
final class PlayerRules {
  private let scenario: PlayerScenario
  private(set) var failure: PlayerFailure?

  private(set) var title: Int?
  /// The listener wants audio.
  private(set) var wants = false
  private(set) var hasEnded = false
  /// Where the next audio may start. Nil while it should carry on from `place`.
  private(set) var aims: [ClosedRange<Double>]?
  /// Where the listener's last move was going, until audio starts there or they ask for another.
  private(set) var destination: Double?
  /// The end of the last audio heard.
  private(set) var place: Double?
  private(set) var pausedAt: Double?
  private(set) var timer = Timer.none
  /// The longest the controller has been kept waiting since things last settled.
  private var longestHitch = 0.0

  private var reported = 0.0
  private var heard = 0.0
  /// Audio heard before a seek landed: the player may count it or not.
  private var heardBeforeLanding = 0.0
  /// Times a start, a seek, a wait or a hitch may have cost a report.
  private var disturbances = 0

  private var chosenTimer: PlayerEvent?
  private var timerRanOutAt: Double?
  private var interruptedItem: String?

  private var ads: [PlayerSkipRange] = []
  /// Ads to be heard, or already skipped, until a move back before one.
  private var playableAds: [PlayerSkipRange] = []
  /// Ads the listener brought back, which stay for the whole load.
  private var undoneAds: [PlayerSkipRange] = []
  /// Ads that may be played or skipped: ones the load began in that a smart rewind went back past
  /// the start of or a forward skip went on in, and late ones that start where the listener moved to.
  private var passedAds: [PlayerSkipRange] = []
  /// Where the load began or the listener last moved to. An ad is played by someone who went into it.
  private var landing: (position: Double, isMove: Bool) = (0, false)
  private var secondsInAd = 0.0

  enum Timer: Equatable {
    case none
    case countdown(remaining: Double)
    case clock(deadline: Double)
    /// `isEnd` follows the title's end as its length is corrected.
    case place(Double, isEnd: Bool)
  }

  init(scenario: PlayerScenario) { self.scenario = scenario }

  func fail(_ rule: PlayerRule, _ detail: String) {
    if failure == nil { failure = PlayerFailure(rule: rule, detail: detail) }
  }

  // MARK: - What the listener does

  func starts(_ title: Int, at position: Double, usesIntro: Bool) {
    if title != self.title, case .place = timer { timer = .none }
    self.title = title
    place = nil
    hasEnded = false
    pausedAt = nil
    ads = []
    playableAds = []
    undoneAds = []
    passedAds = []
    landing = (position, false)
    secondsInAd = 0
    aims = [Self.about(position)]
    destination = nil
    if position == 0, usesIntro { aims?.append(Self.about(Double(scenario.intro))) }
    if let map = SimulatedTitle.all[title].trimMap {
      aims = aims.map { $0 + $0.map { Self.about(map.snapped($0.lowerBound)) } }
    }
    wants = false
    disturbances += 1
  }

  func learns(ads: [PlayerSkipRange]) {
    self.ads = ads
    secondsInAd = 0
    playableAds += ads.filter { ad in
      landing.position < ad.end && (landing.isMove ? ad.start <= landing.position : ad.start < landing.position)
    }
    // Moved to exactly where an ad turns out to start: no one asked to hear it, or to miss it.
    if landing.isMove { passedAds += ads.filter { $0.start == landing.position } }
  }

  func changesSpeed() { disturbances += 1 }

  func undoes(_ ad: PlayerSkipRange, state: PlayerState) {
    moves(to: ad.start, state: state)
    undoneAds += ads.filter { $0.overlaps(ad) }
  }

  /// Play, resume, or the system resuming after an interruption.
  func plays(state: PlayerState, now: Double) {
    guard title != nil, hasEnded == false else { return }
    if wants == false, scenario.smartRewind, let pausedAt {
      let rewind = SmartRewind.rewindSeconds(pausedFor: now - pausedAt)
      if rewind > 0 {
        destination = nil
        let lowest = max(0, state.globalPosition - rewind - 0.01)
        if landing.isMove == false {
          passedAds += ads.filter { lowest <= $0.start && $0.start < landing.position && landing.position < $0.end }
        }
        // With no need to rewind, it carries on from the last audio heard.
        let stopped = place.map { abs($0 - state.globalPosition) < 7 ? $0 : 0 } ?? 0
        aims = (aims ?? []) + [lowest...max(lowest, state.globalPosition + 0.05, stopped)]
      }
    }
    wantsAudio(now: now, displayed: state.globalPosition, total: state.item?.timeline.totalDuration ?? 0)
  }

  private func wantsAudio(now: Double, displayed: Double, total: Double) {
    let wasWanted = wants
    wants = true
    pausedAt = nil
    disturbances += 1
    guard wasWanted == false else { return }
    dropClockTimerPassedWhilePaused(now: now, wasWanted: wasWanted)
    if timer == .none, scenario.restartsSleepTimer, let chosenTimer, let timerRanOutAt,
      now - timerRanOutAt <= PlayerSimulation.restartWindow
    {
      setTimer(chosenTimer, displayed: displayed, total: total, now: now)
    }
    timerRanOutAt = nil
  }

  func pauses(now: Double, isListener: Bool = true) {
    if wants { pausedAt = now }
    wants = false
    disturbances += 1
    if isListener { interruptedItem = nil }
  }

  func stops() {
    wants = false
    title = nil
    place = nil
    aims = nil
    destination = nil
    timer = .none
    interruptedItem = nil
    pausedAt = nil
  }

  /// - Parameter passesAds: a skip forward says "get me past this", so it never plays the ad it lands in.
  func moves(to target: Double, state: PlayerState, passesAds: Bool = false) {
    guard let title, hasEnded == false else { return }
    let total = state.item?.timeline.totalDuration ?? target
    let landing = min(max(target, 0), total)
    aims = [Self.about(landing)]
    destination = landing
    if let map = SimulatedTitle.all[title].trimMap { aims?.append(Self.about(map.snapped(landing))) }
    disturbances += 1
    secondsInAd = 0
    playableAds.removeAll { landing < $0.start }
    let landedIn = ads.filter { $0.start <= landing && landing < $0.end }
    if passesAds == false {
      playableAds += landedIn
    } else if self.landing.isMove == false {
      let start = self.landing.position
      passedAds += landedIn.filter { $0.start < start && start < $0.end }
    }
    self.landing = (landing, true)
  }

  func interruptionBegins(now: Double) {
    guard wants, let title else { return }
    interruptedItem = SimulatedTitle.all[title].itemID
    pauses(now: now, isListener: false)
  }

  func interruptionEnds(resume: Bool, state: PlayerState, now: Double) {
    let interrupted = interruptedItem
    interruptedItem = nil
    guard resume, let title, interrupted == SimulatedTitle.all[title].itemID else { return }
    plays(state: state, now: now)
  }

  func outputLost(now: Double) {
    pauses(now: now, isListener: true)
  }

  // MARK: - Sleep timers

  /// Chosen by the listener.
  func chooses(_ choice: PlayerEvent, state: PlayerState, now: Double) {
    timerRanOutAt = nil
    if case .cancelSleep = choice {
      timer = .none
      chosenTimer = nil
      return
    }
    chosenTimer = choice
    // A restart gets the length it had, not a time of day that has passed.
    if case .sleepAtClock(let seconds) = choice { chosenTimer = .sleepIn(seconds: seconds) }
    setTimer(choice, displayed: state.globalPosition, total: state.item?.timeline.totalDuration, now: now)
  }

  func extends(by seconds: Double, now: Double) {
    switch timer {
    // Too late: its time has come.
    case .clock(let deadline) where deadline <= now: timer = .none
    case .countdown(let remaining): timer = .countdown(remaining: remaining + seconds)
    case .clock(let deadline): timer = .clock(deadline: deadline + seconds)
    case .none, .place: break
    }
  }

  private func setTimer(_ choice: PlayerEvent, displayed: Double, total: Double?, now: Double) {
    switch choice {
    case .sleepIn(let seconds): timer = seconds > 0 ? .countdown(remaining: Double(seconds)) : .none
    case .sleepAtClock(let seconds): timer = seconds > 0 ? .clock(deadline: now + Double(seconds)) : .none
    case .sleepAtEnd: timer = total.map { .place($0, isEnd: true) } ?? .none
    case .sleepAfterChapters(let count):
      guard let title, let total, count > 0 else {
        timer = .none
        return
      }
      let chapters = SimulatedTitle.all[title].chapters
      guard let playing = chapters.lastIndex(where: { $0.start <= displayed && displayed <= $0.end }) else {
        timer = .place(total, isEnd: true)
        return
      }
      let end = chapters[min(playing + count, chapters.count) - 1].end
      timer = .place(end, isEnd: end > total - 1)
    default: break
    }
  }

  /// A clock-time timer whose time comes while nothing is playing is cancelled.
  private func dropClockTimerPassedWhilePaused(now: Double, wasWanted: Bool) {
    if case .clock(let deadline) = timer, deadline <= now, wasWanted == false { timer = .none }
  }

  private func timerFired(displayed: Double, now: Double) {
    // The player counts from its own start, a moment before the first sound.
    let early = 0.2 + 0.1 * Double(disturbances)
    switch timer {
    case .none: fail(.sleepTimersAreKept, "a sleep timer fired and none was set")
    case .countdown(let remaining):
      if remaining > early { fail(.sleepTimersAreKept, "a countdown fired \(remaining) s early") }
    case .clock(let deadline):
      if deadline - now > 0.01 { fail(.sleepTimersAreKept, "a clock timer fired \(deadline - now) s early") }
    case .place(let target, _):
      if max(displayed, place ?? 0) < target - 0.1 {
        fail(.sleepTimersAreKept, "a chapter timer for \(target) fired at \(displayed)")
      }
    }
    timer = .none
    timerRanOutAt = now
  }

  // MARK: - What comes out of the speaker

  func hears(_ sound: SimulatedSound, state: PlayerState, now: Double) {
    guard sound.seconds > 1e-9 else { return }
    heard += sound.seconds
    guard wants else {
      return fail(.silenceIsKept, "audio at \(sound.from) with nothing asking for it (phase \(state.phase))")
    }
    guard sound.resource.title == title else { return fail(.placeHolds, "the wrong title is playing") }
    if abs(sound.rate - state.rate) > 0.001 {
      fail(.itSettles, "playing at \(sound.rate)× and showing \(state.rate)×")
    }
    checkVolume(sound)
    countDown(sound, now: now)
    guard sound.isBeforeSeekLanded == false else {
      heardBeforeLanding += sound.seconds
      return
    }
    let offset = SimulatedTitle.all[sound.resource.title].start(ofFile: sound.resource.file)
    let (from, to) = (offset + sound.from, offset + sound.to)
    // A move as a file runs out: the next file sounds until the player hears of the ending.
    if aims != nil, let place, abs(from - place) <= 0.05, sound.resource.file > 0,
      sound.from < (longestHitch + 0.1) * sound.rate
    {
      heardBeforeLanding += sound.seconds
      self.place = to
      return
    }
    if let aims {
      if aims.contains(where: { $0.lowerBound - 0.05 <= from && from <= $0.upperBound + 0.05 }) == false {
        fail(.placeHolds, "audio started at \(from), not in \(aims)")
      }
      self.aims = nil
      destination = nil
    } else if let place, abs(from - place) > 0.05 {
      fail(.placeHolds, "audio went from \(place) to \(from) with no one asking")
    }
    checkAds(from: from, to: to, sound: sound)
    place = to
  }

  private func checkVolume(_ sound: SimulatedSound) {
    var faded = false
    switch timer {
    case .countdown(let remaining): faded = remaining < SleepTimerFade.windowSeconds + 5
    case .clock: faded = true
    case .none, .place: break
    }
    if faded == false, sound.volume < 1 { fail(.itSettles, "playing at volume \(sound.volume) with no timer ending") }
  }

  private func countDown(_ sound: SimulatedSound, now: Double) {
    // One background report at the slowest speed, or the heartbeat.
    let late = 5.3 + longestHitch
    switch timer {
    case .none: break
    case .countdown(let remaining):
      timer = .countdown(remaining: remaining - sound.seconds)
      if remaining - sound.seconds < -late { fail(.sleepTimersAreKept, "a countdown is \(late) s overdue") }
    case .clock(let deadline):
      if now - max(deadline, now - sound.seconds) > late {
        fail(.sleepTimersAreKept, "a clock timer is overdue")
      } else if now - deadline > late + 1, sound.seconds > 1 {
        fail(.sleepTimersAreKept, "a clock timer is overdue")
      }
    case .place(let target, let isEnd):
      if isEnd == false, sound.isBeforeSeekLanded == false, let place, place - target > (late + 1) * sound.rate,
        aims == nil, sound.seconds > late
      {
        fail(.sleepTimersAreKept, "a chapter timer for \(target) is overdue at \(place)")
      }
    }
  }

  private func checkAds(from: Double, to: Double, sound: SimulatedSound) {
    guard let ad = ads.first(where: { $0.start <= from + 0.01 && from < $0.end && to > $0.start }),
      playableAds.contains(ad) == false, undoneAds.contains(ad) == false
    else {
      secondsInAd = 0
      return
    }
    secondsInAd += to - from
    if secondsInAd > 0.3 + longestHitch * sound.rate + (sound.trim == nil ? 0 : 7) {
      fail(.placeHolds, "\(secondsInAd) s of the ad at \(ad.start) played")
    }
  }

  // MARK: - What the player says

  func hitches(for seconds: Double) {
    longestHitch = max(longestHitch, seconds)
    disturbances += 1
  }

  struct Step {
    let before: PlayerState
    let after: PlayerState
    let events: [PlaybackProgressEvent]
    /// The engine was given a file to load.
    let loads: Bool
    /// The step was the engine saying the file had ended.
    let isFileEnd: Bool
    /// The engine has nothing left to play.
    let hasRunOut: Bool
    /// The distance a skip asked for.
    var skip: Double?
    /// The title before a start replaced it.
    var replacedTitle: Int?
    let now: Double
  }

  func check(_ step: Step) {
    // Reload where the player is: nothing else asked for a place.
    if step.loads, step.isFileEnd == false, aims == nil, hasEnded == false, title != nil {
      aims = [Self.about(step.before.globalPosition), Self.about(snapped(step.before.globalPosition))]
      disturbances += 1
    }
    for event in step.events { check(event, in: step) }
    checkListening(step)
    checkDisplay(step)
    checkTimer(step)
  }

  private func check(_ event: PlaybackProgressEvent, in step: Step) {
    let named = SimulatedTitle.all.firstIndex { $0.itemID == event.itemId && $0.episodeID == event.episodeID }
    if named != title, named != step.replacedTitle, title != nil {
      fail(.oldEventsAreInert, "a report for \(event.itemId) after it was replaced")
    }
    if event.listenedDelta < 0 || event.listenedDelta.isFinite == false {
      fail(.listeningIsCountedOnce, "\(event.listenedDelta) s reported")
    }
    reported += event.listenedDelta
    if event.phase == .buffering || event.phase == .seeking || event.phase == .preparing { disturbances += 1 }
    if let ad = event.skippedRange { skipped(ad, event: event, step: step) }
    if event.sleepTimerExpiry == .expired {
      // Moving past a chapter timer's place fires it at once.
      timerFired(displayed: max(step.before.globalPosition, step.after.globalPosition), now: step.now)
      if wants { pausedAt = step.now }
      wants = false
    }
    if event.segmentEnd == .reached {
      if wants { pausedAt = step.now }
      wants = false
      aims = [Self.about(event.currentTime)]
      destination = event.currentTime
    }
    if event.phase == .stalled { wants = false }
    if event.phase == .ended { ended(event, step: step) }
  }

  private func skipped(_ ad: PlayerSkipRange, event: PlaybackProgressEvent, step: Step) {
    let covered = ads.filter { $0.overlaps(ad) }
    if covered.isEmpty { fail(.placeHolds, "skipped \(ad.start) to \(ad.end), which is no ad") }
    if covered.contains(where: {
      undoneAds.contains($0) || (playableAds.contains($0) && passedAds.contains($0) == false)
    }) {
      fail(.placeHolds, "skipped an ad again: \(ad.start)")
    }
    let reached = step.skip.map { step.before.globalPosition + $0 } ?? max(step.after.globalPosition, place ?? 0)
    if reached < ad.start - 0.1 { fail(.placeHolds, "skipped the ad at \(ad.start) from \(reached)") }
    playableAds += covered
    if event.phase != .ended {
      aims = [Self.about(ad.end), Self.about(snapped(ad.end))]
      destination = ad.end
    }
    disturbances += 1
  }

  private func ended(_ event: PlaybackProgressEvent, step: Step) {
    guard let title else { return }
    // PSIM-E1: a command to a finished title repeats its ending until the next load, and
    // `PlaybackModel` acts on one ending per load.
    if hasEnded {
      if step.replacedTitle != nil { fail(.oneEnding, "ended twice") }
      return
    }
    let total = step.before.item?.timeline.totalDuration ?? 0
    let end = SimulatedTitle.all[title].realEnd
    let reached = max(place ?? 0, aims?.map(\.upperBound).max() ?? 0)
    let bySkip = step.skip.map { step.before.globalPosition + $0 > total } ?? false
    let byCut = event.skippedRange?.endsItem ?? false
    let byOutro = scenario.outro > 0 && reached >= end - Double(scenario.outro) - 0.1
    if bySkip == false, byCut == false, byOutro == false, step.isFileEnd == false || step.hasRunOut == false,
      reached < min(end, total) - 1.1
    {
      fail(.oneEnding, "ended at \(reached) of \(end)")
    }
    hasEnded = true
    wants = false
    aims = nil
    pausedAt = nil
    if case .place = timer, event.sleepTimerExpiry == .none { timer = .none }
  }

  /// A place inside a trimmed pause is its end.
  func snapped(_ position: Double) -> Double {
    title.flatMap { SimulatedTitle.all[$0].trimMap }?.snapped(position) ?? position
  }

  private func checkListening(_ step: Step) {
    let over = reported - heard
    if over > 0.1 + 0.5 * Double(disturbances) {
      fail(.listeningIsCountedOnce, "\(reported) s reported and \(heard) s heard")
    }
  }

  /// A report queued just as a seek lands can still say the old place, until the next one. This far
  /// out, for half a second, nobody would notice; the place jumping back would be a skip's length.
  private static let staleReading = 0.51

  private func checkDisplay(_ step: Step) {
    guard title != nil, hasEnded == false else { return }
    let shown = step.after.globalPosition
    if let aims {
      // The engine takes a clock up to half a second short of where it is going as its arrival.
      if aims.contains(where: { $0.lowerBound - 0.51 <= shown && shown <= $0.upperBound + Self.staleReading }) == false
      {
        fail(.placeHolds, "showing \(shown) while going to \(aims)")
      }
    } else if let place {
      let map = title.flatMap { SimulatedTitle.all[$0].trimMap }
      func played(_ position: Double) -> Double { map?.playedTime(forSource: position) ?? position }
      var interval = scenario.events.contains(.background) ? 2.0 : 0.5
      // A new file's first report can beat the news that the last file ended, and is refused.
      if let title,
        SimulatedTitle.all[title].files.indices.contains(where: { file in
          let start = SimulatedTitle.all[title].start(ofFile: file)
          return start <= place && place <= start + interval + 0.1
        })
      {
        interval *= 2
      }
      let behind = min(played(place) - played(shown), place - shown)
      if behind > interval + 0.1 + longestHitch * step.after.rate || shown - place > Self.staleReading {
        fail(.placeHolds, "showing \(shown) while hearing \(place)")
      }
    }
  }

  private func checkTimer(_ step: Step) {
    dropClockTimerPassedWhilePaused(now: step.now, wasWanted: wants)
    let isRunning = step.after.sleepTimer.mode != .off
    if timer == .none, isRunning, case .countdown = step.after.sleepTimer.mode,
      step.after.sleepTimer.stopsAtClockTime
    {
      // Noticed at the next command. Nothing is playing to be stopped.
      return
    }
    if (timer != .none) != isRunning {
      fail(.sleepTimersAreKept, "the listener's timer is \(timer) and the player's is \(step.after.sleepTimer.mode)")
    }
    if case .place(_, isEnd: true) = timer, let total = step.after.item?.timeline.totalDuration {
      timer = .place(total, isEnd: true)
    }
  }

  // MARK: - Once everything has had time

  func checkSettled(state: PlayerState, isSounding: Bool) {
    defer { longestHitch = 0 }
    if case .failed = state.phase {
      if isSounding { fail(.itSettles, "sounding after a failure") }
      return
    }
    if wants, isSounding == false { fail(.itSettles, "silent in \(state.phase) when it should play") }
    if wants, isSounding, state.phase != .playing { fail(.itSettles, "playing in \(state.phase)") }
    if wants != state.isPlaybackIntended { fail(.itSettles, "wanted \(wants), intended \(state.isPlaybackIntended)") }
    if [.preparing, .buffering, .seeking].contains(state.phase) { fail(.itSettles, "left \(state.phase)") }
    let lost = heard - heardBeforeLanding - reported
    if lost > 0.1 + 4.5 * Double(disturbances) {
      fail(.listeningIsCountedOnce, "\(lost) s of \(heard) s never reported")
    }
  }

  private static func about(_ position: Double) -> ClosedRange<Double> { position...position }
}
