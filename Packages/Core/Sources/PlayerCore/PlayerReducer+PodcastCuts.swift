/// Per-load source seconds. A bookmark at zero and an ordinary Play at zero have different intent.
public struct PodcastCuts: Sendable, Equatable {
  let intro: Double
  let outro: Double
  let automaticStart: Bool

  public init(intro: Int = 0, outro: Int = 0, automaticStart: Bool = false) {
    self.intro = (0...600).contains(intro) ? Double(intro) : 0
    self.outro = (0...600).contains(outro) ? Double(outro) : 0
    self.automaticStart = automaticStart
  }

  public var resuming: Self {
    Self(intro: Int(intro), outro: Int(outro))
  }
}

struct PodcastPass: Sendable {
  var cuts = PodcastCuts()
  var introPending = false
  var positioningGeneration: Int?
  var positioningTarget: Double?
  var introFloor: Double?
  var measuredEnd: Double?
  var measurementGeneration: Int?

  init() {}

  init(item: PlayerItem, start: Double) {
    guard item.episodeID != nil, item.timeline.tracks.count == 1 else { return }
    cuts = item.podcastCuts
    introPending = cuts.automaticStart && start == 0 && cuts.intro > 0
  }

  mutating func observe(_ duration: Double, generation: Int) {
    measurementGeneration = generation
    measuredEnd = duration.isFinite && duration - cuts.intro - cuts.outro >= 30 ? duration : nil
  }
}

extension PlayerReducer {
  /// Only an engine measurement can authorise an early finish. A feed length or advancing
  /// position grows the progress timeline but cannot tell us that speech has ended.
  var podcastOutro: Double? {
    guard podcastPass.cuts.outro > 0, podcastPass.measurementGeneration == generation,
      let end = podcastPass.measuredEnd, segment == nil
    else { return nil }
    if case .endOfChapter = state.sleepTimer.mode, endBehaviorAtItemEnd() != .stop { return nil }
    return end - podcastPass.cuts.outro
  }

  mutating func positionPodcastIntro(now: Double) -> PlayerStepResult? {
    guard podcastPass.introPending else { return nil }
    podcastPass.introPending = false
    guard podcastPass.measurementGeneration == generation, podcastPass.measuredEnd != nil,
      reportedPosition == 0, segment == nil, let item = state.item
    else { return nil }
    let target = trimSnapped(podcastPass.cuts.intro, in: item)
    guard target > state.globalPosition else { return nil }
    podcastPass.positioningGeneration = generation
    podcastPass.positioningTarget = target
    // Keep progress at the actual start until AVFoundation confirms the jump. A second
    // readiness or buffering callback is not a seek completion.
    guard let event = checkpoint(now: now, newPhase: .seeking) else { return nil }
    return PlayerStepResult(
      effects: [.positionAfterIntro(localOffset: target, generation: generation)],
      progressEvents: [event])
  }

  var positioningIntro: Bool { podcastPass.positioningGeneration == generation }

  mutating func introPositioned(generation gen: Int, landed: Bool, now: Double) -> PlayerStepResult {
    guard generation == gen, positioningIntro, state.phase == .seeking, let item = state.item else {
      return .none
    }
    podcastPass.positioningGeneration = nil
    if !landed || podcastPass.measuredEnd == nil {
      return armingSkipBoundary(handleSeek(toGlobalOffset: 0, now: now))
    }
    let target = trimSnapped(podcastPass.cuts.intro, in: item)
    state.globalPosition = target
    podcastPass.introFloor = target
    if state.isPlaybackIntended, let ad = forwardSkipCarry(landingAt: target) {
      return armingSkipBoundary(skippingPast(ad, now: now))
    }
    return armingSkipBoundary(resolveReady(now: now))
  }

  mutating func applyPodcastOrAdSkip(
    to tick: PlayerStepResult, event: AudioEngineEvent, from previous: Double,
    wasPlaying: Bool, now: Double
  ) -> PlayerStepResult {
    if case .positionUpdated(let gen, _) = event, generation == gen, wasPlaying,
      state.phase == .playing, state.isPlaybackIntended, !tick.progressEvents.isEmpty,
      let outro = podcastOutro, previous < outro,
      state.globalPosition >= outro - Self.segmentEndEpsilon
    {
      if case .countdown(let remaining) = state.sleepTimer.mode,
        now - sleepTimerCheckpoint >= remaining
      {
        return tick
      }
      let end = finishPodcast(now: now)
      return PlayerStepResult(
        effects: tick.effects + end.effects, progressEvents: tick.progressEvents + end.progressEvents)
    }
    return applySkipRule(to: tick, event: event, from: previous, now: now)
  }

  mutating func finishPodcast(now: Double) -> PlayerStepResult {
    let behavior = endBehaviorAtItemEnd()
    return completeItem(now: now, endBehavior: behavior, expiresTimer: behavior == .stop, carryCountdown: true)
  }
}
