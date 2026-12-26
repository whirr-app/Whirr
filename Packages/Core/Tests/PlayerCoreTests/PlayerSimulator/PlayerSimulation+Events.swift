@testable import PlayerCore

/// What each event does: what the app would send for it, and what the rules should expect.
extension PlayerSimulation {
  func apply(_ event: PlayerEvent) async {
    switch event {
    case .seek, .skip, .nextChapter, .previousChapter, .undoSkip: await deliverReportsUnderWay()
    default: break
    }
    switch event {
    case .start(let title, let position): await start(title, at: position)
    case .openPaused(let title, let position):
      if rules.title == nil { await start(title, at: position, plays: false) }
    case .play: await play()
    case .pause: await pause(.pause)
    case .toggle: await toggle()
    case .stop:
      rules.stops()
      await send(.stop)
    case .retry: await send(.retry)
    case .seek(let target): await move(to: Double(target), by: .seek(toGlobalOffset: Double(target)))
    case .skip(let delta): await skip(by: Double(delta))
    case .nextChapter, .previousChapter: await changeChapter(forward: event == .nextChapter)
    case .speed(let percent):
      rules.changesSpeed()
      await send(.setRate(Double(percent) / 100))
    case .wait(let milliseconds): await advance(Double(milliseconds) / 1000)
    case .background: engine.setForeground(false)
    case .foreground: engine.setForeground(true)
    case .hitch(let milliseconds):
      let seconds = Double(milliseconds) / 1000
      heldUntil = max(heldUntil, schedule.now + seconds)
      schedule.after(seconds) {}
      rules.hitches(for: seconds)
    case .networkLost: engine.player.setNetwork(up: false)
    case .networkBack: engine.player.setNetwork(up: true)
    case .refuseStream(let renews):
      guard isStreaming else { return }
      renewer.works = renews
      engine.player.failFront(.init(isRecoverable: true, isAuthenticationFailure: true, message: "refused"))
    case .engineFails: engine.player.failFront(.init(isRecoverable: true, message: "failed"))
    case .mediaServicesReset: engine.resetMediaServices()
    case .downloadFinishes: await promote()
    case .sleepIn(let seconds): await choose(event, .custom(seconds: Double(seconds)))
    case .sleepAtClock(let seconds): await choose(event, .untilClockTime(secondsFromNow: Double(seconds)))
    case .sleepAfterChapters(let count): await choose(event, .endOfChapters(count: count))
    case .sleepAtEnd: await choose(event, .endOfItem)
    case .cancelSleep: await choose(event, .off)
    case .extendSleep(let seconds):
      rules.extends(by: Double(seconds), now: schedule.now)
      await send(.extendSleepTimer(by: Double(seconds)))
    case .interruptionBegins, .interruptionEnds, .outputLost: await system(event)
    case .undoSkip: await undoSkip()
    case .trimSilences(let isOn):
      isTrimOn = isOn
      await sendTrim()
    case .stopAtChapterEnd(let isOn): await send(.setChapterStop(isOn))
    case .settle: await settle()
    }
  }

  // MARK: - Starting

  /// `PlaybackModel.loadPreparedSession`: load, what is known about the episode, then play.
  func start(_ number: Int, at position: Int, plays: Bool = true) async {
    let title = SimulatedTitle.all[number]
    var item = title.item(isStreaming: scenario.isStreamed)
    if title.episodeID != nil {
      item.podcastCuts = PodcastCuts(intro: scenario.intro, outro: scenario.outro, automaticStart: true)
    }
    await load(number, item: item, at: Double(position), plays: plays, usesIntro: true)
  }

  private func load(_ number: Int, item: PlayerItem, at position: Double, plays: Bool, usesIntro: Bool) async {
    let title = SimulatedTitle.all[number]
    let replaced = rules.title
    loads += 1
    isStreaming = item.isStreaming
    pausedWhileWaiting = false
    lastSkip = nil
    engine.configure(title: number, isStreamed: item.isStreaming, isTrimPrepared: scenario.isTrimPrepared)
    let isEpisode = title.episodeID != nil && item.isStreaming == false
    let trim = isEpisode && isTrimOn && scenario.trim == .withLoad ? title.trimMap : nil
    let start = min(position, item.timeline.totalDuration)
    rules.starts(number, at: start, usesIntro: usesIntro && title.episodeID != nil && scenario.intro > 0)
    await send(
      .load(item: item, initialGlobalPosition: position, rate: controller.state.rate, trim: trim),
      replacing: replaced)
    if isEpisode { await expectAnalysis(of: loads) }
    if plays {
      rules.plays(state: controller.state, now: schedule.now)
      await send(.play)
    }
  }

  private func expectAnalysis(of load: Int) async {
    switch scenario.ads {
    case .never: break
    case .withLoad: await sendAds()
    case .after(let seconds): schedule.after(Double(seconds)) { [weak self] in self?.inbox.append(.ads(load: load)) }
    }
    if case .after(let seconds) = scenario.trim, isTrimOn {
      schedule.after(Double(seconds)) { [weak self] in self?.inbox.append(.trim(load: load)) }
    }
  }

  func sendAds() async {
    guard let number = rules.title else { return }
    let title = SimulatedTitle.all[number]
    // What was heard before the ads were known is not held against the player.
    engine.player.catchUp()
    rules.learns(ads: title.ads)
    await send(.setSkipRanges(itemID: title.itemID, episodeID: title.episodeID, ranges: title.ads))
  }

  func sendTrim() async {
    guard let number = rules.title, isStreaming == false else { return }
    let title = SimulatedTitle.all[number]
    guard title.episodeID != nil else { return }
    await send(.setTrimMap(itemID: title.itemID, episodeID: title.episodeID, map: isTrimOn ? title.trimMap : nil))
  }

  /// The same title opened again where the player shows it, as a stream that died is.
  private func reopen(at position: Double, isStreamed: Bool, plays: Bool) async {
    guard let number = rules.title else { return }
    var item = SimulatedTitle.all[number].item(isStreaming: isStreamed)
    item.podcastCuts = controller.state.item?.podcastCuts.resuming ?? PodcastCuts()
    await load(number, item: item, at: position, plays: plays, usesIntro: false)
  }

  /// `PlaybackModel.performPromotion`.
  private func promote() async {
    guard isStreaming, rules.title != nil else { return }
    switch controller.state.phase {
    case .playing, .paused, .buffering, .stalled: break
    default: return
    }
    await reopen(at: controller.state.globalPosition, isStreamed: false, plays: controller.isPlaybackIntended)
  }

  // MARK: - Transport

  private func play(_ intent: PlayerIntent = .play) async {
    guard let number = rules.title else { return }
    let state = controller.state
    switch state.phase {
    case .ended: return await start(number, at: 0)
    case .failed where canChangeIntent == false: return await send(intent)
    default: break
    }
    if isStreaming, state.isPlaybackIntended == false,
      state.phase == .stalled || state.phase == .buffering || pausedWhileWaiting
    {
      return await reopen(at: state.globalPosition, isStreamed: true, plays: true)
    }
    rules.plays(state: state, now: schedule.now)
    await send(intent)
  }

  /// `SharedPlaybackController` tells the interruption policy of every pause the listener makes.
  private func pause(_ intent: PlayerIntent) async {
    interruptions.userDidPause()
    // PSIM-E2: after a failure that nothing will recover unasked, only Retry does anything.
    if rules.title != nil, canChangeIntent { rules.pauses(now: schedule.now) }
    await send(intent)
  }

  private var canChangeIntent: Bool {
    guard case .failed(let failure) = controller.state.phase else { return true }
    return failure.isAuthenticationFailure
  }

  private func toggle() async {
    if controller.isPlaybackIntended { await pause(.toggle) } else { await play(.toggle) }
  }

  private func move(to target: Double, by intent: PlayerIntent) async {
    if canMove { rules.moves(to: target, state: controller.state) }
    await send(intent)
  }

  /// The phases that refuse to move, as `PlayerReducer.isLegalForPlayheadMovement` documents.
  private var canMove: Bool {
    switch controller.state.phase {
    case .idle, .ended, .stalled, .failed: false
    default: rules.title != nil
    }
  }

  private func skip(by delta: Double) async {
    // Skips add up, however quickly they are tapped.
    let shown = controller.state.globalPosition
    var from = rules.destination ?? shown
    if abs(rules.snapped(from) - shown) < 0.05 { from = shown }
    if canMove, delta != 0 { rules.moves(to: from + delta, state: controller.state, passesAds: delta > 0) }
    await send(.skip(by: delta), skip: delta)
  }

  private func changeChapter(forward: Bool) async {
    let shown = controller.state.globalPosition
    if canMove, let number = rules.title {
      let chapters = SimulatedTitle.all[number].chapters
      let playing = chapters.lastIndex { $0.start <= shown && shown <= $0.end }
      let next =
        playing.map { $0 + 1 < chapters.count ? chapters[$0 + 1].start : nil }
        ?? chapters.first { $0.start > shown }?.start
      let previous =
        playing.map { index in
          index > 0 && shown - chapters[index].start <= 3 ? chapters[index - 1].start : chapters[index].start
        } ?? chapters.last { $0.start <= shown }?.start
      if let target = forward ? next : previous { rules.moves(to: target, state: controller.state) }
    }
    await send(forward ? .nextChapter : .previousChapter)
  }

  private func undoSkip() async {
    guard let lastSkip, canMove, let title = rules.title else { return }
    // Having gone back before a break of several ads, there is nothing to go back to: the player
    // stays where it is.
    guard SimulatedTitle.all[title].ads.contains(lastSkip) || controller.state.globalPosition >= lastSkip.start
    else { return }
    rules.undoes(lastSkip, state: controller.state)
    await send(.undoSkip(lastSkip))
  }

  private func choose(_ event: PlayerEvent, _ duration: SleepTimerDuration) async {
    rules.chooses(event, state: controller.state, now: schedule.now)
    await send(.setSleepTimer(duration))
  }

  // MARK: - The system

  /// `AudioInterruptionRouteAdapter`, whose policies are the real ones.
  private func system(_ event: PlayerEvent) async {
    let state = controller.state
    let action: PlaybackInterruptionPolicy.Action
    switch event {
    case .interruptionBegins:
      if canChangeIntent { rules.interruptionBegins(now: schedule.now) }
      action = interruptions.handle(
        .began, phase: state.phase, itemId: state.item?.id, isPlaybackIntended: state.isPlaybackIntended)
    case .interruptionEnds(let resume):
      rules.interruptionEnds(resume: resume, state: state, now: schedule.now)
      action = interruptions.handle(
        .ended(shouldResume: resume), phase: state.phase, itemId: state.item?.id,
        isPlaybackIntended: state.isPlaybackIntended)
    default:
      if canChangeIntent { rules.outputLost(now: schedule.now) }
      interruptions.outputRouteWasLost()
      let route = RouteChangePolicy().handle(
        .oldDeviceUnavailable, phase: state.phase, isPlaybackIntended: state.isPlaybackIntended)
      action = route == .pause ? .pause : .none
    }
    switch action {
    case .pause: await send(.pause)
    case .resume: await resumeAfterInterruption()
    case .none: note("  nothing to do")
    }
  }

  private func resumeAfterInterruption() async {
    let state = controller.state
    if isStreaming, state.phase == .stalled || state.phase == .buffering || pausedWhileWaiting {
      return await reopen(at: state.globalPosition, isStreamed: true, plays: true)
    }
    await send(.play)
  }

  private func settle() async {
    engine.player.setNetwork(up: true)
    await advance(max(0, heldUntil - schedule.now) + 25)
    // An ad may have come round at the last moment.
    if controller.state.phase == .seeking { await advance(1) }
    rules.checkSettled(state: controller.state, isSounding: engine.player.isSounding)
  }
}
