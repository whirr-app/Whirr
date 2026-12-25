import Testing

@testable import PlayerCore

@Suite struct PodcastCutsTests {
  private func loaded(
    duration: Double? = 100, start: Double = 0, automatic: Bool = true, streaming: Bool = false
  ) throws -> PlayerReducer {
    var reducer = PlayerReducer(now: 0)
    var item = try PlayerItem(
      id: "show", episodeID: "episode",
      timeline: PlaybackTimeline(tracks: [PlaybackTrack(index: 0, duration: 100)]),
      isStreaming: streaming)
    item.podcastCuts = PodcastCuts(intro: 10, outro: 20, automaticStart: automatic)
    _ = reducer.handle(.load(item: item, initialGlobalPosition: start, rate: 1), now: 0)
    _ = reducer.handle(.play, now: 0)
    if let duration {
      _ = reducer.handle(.durationObserved(generation: 1, localDuration: duration), now: 0)
    }
    return reducer
  }

  @MainActor
  @Test(.timeLimit(.minutes(1))) func controllerPublishesOnlyTheConfirmedIntroPosition() async throws {
    let engine = FakeAudioEngine()
    let controller = PlayerController(engine: engine, clock: ManualClock(now: 0))
    var progress = controller.progressEvents.makeAsyncIterator()
    var item = try PlayerItem(
      id: "show", episodeID: "ep",
      timeline: PlaybackTimeline(tracks: [PlaybackTrack(index: 0, duration: 100)]))
    item.podcastCuts = PodcastCuts(intro: 45, outro: 15, automaticStart: true)
    controller.send(.load(item: item, initialGlobalPosition: 0, rate: 2))
    controller.send(.play)
    #expect(await progress.next()?.phase == .preparing)
    engine.emit(.durationObserved(generation: 1, localDuration: 100))
    engine.emit(.ready(generation: 1))
    let positioning = await progress.next()
    #expect(positioning?.phase == .seeking)
    #expect(positioning?.currentTime == 0)
    let play = await progress.next()
    #expect(play?.phase == .playing)
    #expect(play?.currentTime == 45)
    #expect(play?.speedSavedDelta == 0)
    #expect(engine.seekCalls == [45])
    #expect(engine.playCallCount == 1)
  }

  @Test(arguments: [true, false])
  func positionsBeforeAudioAndFinishesOnce(streaming: Bool) throws {
    var reducer = try loaded(streaming: streaming)
    let first = reducer.handle(.ready(generation: 1), now: 0)
    #expect(first.effects.contains(.positionAfterIntro(localOffset: 10, generation: 1)))
    #expect(!first.effects.contains(.play))
    #expect(first.progressEvents.allSatisfy { $0.skippedRange == nil && $0.listenedDelta == 0 })
    let repeated = reducer.handle(.ready(generation: 1), now: 0)
    #expect(!repeated.effects.contains(.play))
    let ready = reducer.introPositioned(generation: 1, landed: true, now: 0)
    #expect(ready.effects.contains(.play))
    #expect(reducer.armedSkipBoundary == 80)
    let finish = reducer.handle(.positionUpdated(generation: 1, localOffset: 80), now: 70)
    #expect(finish.progressEvents.filter { $0.phase == .ended }.count == 1)
    #expect(finish.progressEvents.last?.currentTime == 100)
    #expect(finish.progressEvents.allSatisfy { $0.skippedRange == nil })
    #expect(finish.progressEvents.reduce(0) { $0 + $1.listenedDelta } == 70)
    let late = reducer.handle(.trackFinished(generation: 1), now: 71)
    #expect(late.progressEvents.isEmpty)
  }

  @Test func manualTargetsAndResumeWin() throws {
    for start in [0.0, 5, 82] {
      var reducer = try loaded(start: start, automatic: start != 0)
      _ = reducer.handle(.ready(generation: 1), now: 0)
      #expect(reducer.state.globalPosition == start)
      _ = reducer.handle(.seek(toGlobalOffset: 85), now: 1)
      _ = reducer.handle(.ready(generation: 1), now: 1)
      _ = reducer.handle(.positionUpdated(generation: 1, localOffset: 86), now: 2)
      #expect(reducer.state.phase == .playing)
    }
  }

  @Test func cancelledPositioningCannotOverrideAListenerMove() throws {
    var reducer = try loaded()
    _ = reducer.handle(.ready(generation: 1), now: 0)
    _ = reducer.handle(.seek(toGlobalOffset: 4), now: 1)
    _ = reducer.introPositioned(generation: 1, landed: false, now: 2)
    _ = reducer.handle(.ready(generation: 1), now: 3)
    #expect(reducer.state.globalPosition == 4)
    #expect(reducer.state.phase == .playing)
  }

  @Test func failedIntroFallsBackOnce() throws {
    var reducer = try loaded()
    _ = reducer.handle(.ready(generation: 1), now: 0)
    let fallback = reducer.introPositioned(generation: 1, landed: false, now: 1)
    #expect(fallback.effects.contains(.seekEngine(localOffset: 0)))
    let play = reducer.handle(.ready(generation: 1), now: 2)
    #expect(play.effects.contains(.play))
    #expect(reducer.state.globalPosition == 0)
  }

  @Test func sleepCountdownCarriesAcrossAnEarlyFinish() throws {
    var reducer = try loaded(automatic: false)
    _ = reducer.handle(.ready(generation: 1), now: 0)
    _ = reducer.handle(.setSleepTimer(.custom(seconds: 110)), now: 0)
    let finish = reducer.handle(.positionUpdated(generation: 1, localOffset: 80), now: 80)
    #expect(finish.progressEvents.last?.endBehavior == .advanceQueue)
    #expect(reducer.state.sleepTimer.mode == .countdown(remainingSeconds: 30))
  }

  @Test func trimReloadWhilePositioningUsesOnlyTheReplacementAsset() throws {
    var reducer = try loaded()
    _ = reducer.handle(.ready(generation: 1), now: 0)
    let map = PlayerTrimMap(cuts: [.init(start: 9, end: 12)])
    _ = reducer.handle(.setTrimMap(itemID: "show", episodeID: "episode", map: map), now: 0)
    _ = reducer.introPositioned(generation: 1, landed: true, now: 0)
    #expect(reducer.state.globalPosition == 0)
    _ = reducer.handle(.durationObserved(generation: 2, localDuration: 100), now: 0)
    let first = reducer.handle(.ready(generation: 2), now: 0)
    #expect(first.effects.contains(.positionAfterIntro(localOffset: 12, generation: 2)))
    _ = reducer.introPositioned(generation: 2, landed: true, now: 0)
    #expect(reducer.state.globalPosition == 12)
    #expect(reducer.armedSkipBoundary == 80)
  }

  @Test func deliberateSkipIntoOverlappingAdPlaysTheCredits() throws {
    var reducer = try loaded(start: 70)
    _ = reducer.handle(.ready(generation: 1), now: 0)
    let ad = PlayerSkipRange(start: 75, end: 90, endsItem: false)
    _ = reducer.handle(.setSkipRanges(itemID: "show", episodeID: "episode", ranges: [ad]), now: 0)
    let manual = reducer.handle(.skip(by: 15), now: 0)
    #expect(manual.effects.contains(.seekEngine(localOffset: 85)))
    _ = reducer.handle(.ready(generation: 1), now: 1)
    _ = reducer.handle(.positionUpdated(generation: 1, localOffset: 86), now: 2)
    #expect(reducer.state.phase == .playing)
    _ = reducer.handle(.seek(toGlobalOffset: 70), now: 3)
    _ = reducer.handle(.ready(generation: 1), now: 4)
    _ = reducer.handle(.positionUpdated(generation: 1, localOffset: 75), now: 9)
    #expect(reducer.state.phase == .ended)
  }

  @Test func endTimerExpiresAndDoesNotAdvance() throws {
    var reducer = try loaded(automatic: false)
    _ = reducer.handle(.ready(generation: 1), now: 0)
    _ = reducer.handle(.setSleepTimer(.endOfItem), now: 0)
    let finish = reducer.handle(.positionUpdated(generation: 1, localOffset: 80), now: 80)
    #expect(finish.progressEvents.last?.sleepTimerExpiry == .expired)
    #expect(finish.progressEvents.last?.endBehavior == .stop)
  }

  @Test func lateDurationOnlyArmsFutureOutro() throws {
    var reducer = try loaded(duration: nil)
    _ = reducer.handle(.ready(generation: 1), now: 0)
    _ = reducer.handle(.positionUpdated(generation: 1, localOffset: 5), now: 5)
    _ = reducer.handle(.durationObserved(generation: 1, localDuration: 95), now: 5)
    #expect(reducer.state.globalPosition == 5)
    #expect(reducer.armedSkipBoundary == 75)
    _ = reducer.handle(.durationObserved(generation: 1, localDuration: 110), now: 5)
    #expect(reducer.armedSkipBoundary == 90)
  }

  @Test func adsOnlyReportTheirOwnPartOfTheCut() throws {
    var reducer = try loaded()
    let ranges = [
      PlayerSkipRange(start: 0, end: 15, endsItem: false),
      PlayerSkipRange(start: 75, end: 85, endsItem: false),
    ]
    _ = reducer.handle(.setSkipRanges(itemID: "show", episodeID: "episode", ranges: ranges), now: 0)
    _ = reducer.handle(.ready(generation: 1), now: 0)
    let first = reducer.introPositioned(generation: 1, landed: true, now: 0)
    #expect(first.progressEvents.last?.skippedRange == PlayerSkipRange(start: 10, end: 15, endsItem: false))
    _ = reducer.handle(.ready(generation: 1), now: 0)
    let last = reducer.handle(.positionUpdated(generation: 1, localOffset: 75), now: 60)
    #expect(last.progressEvents.last?.skippedRange == PlayerSkipRange(start: 75, end: 80, endsItem: true))
    #expect(reducer.state.phase == .ended)
  }

  @Test func minimumAndUnknownDuration() throws {
    for duration: Double? in [nil, .nan, .infinity, 59, 60, 61] {
      var reducer = try loaded(duration: duration)
      _ = reducer.handle(.ready(generation: 1), now: 0)
      _ = reducer.introPositioned(generation: 1, landed: true, now: 0)
      let allowed = duration == 60 || duration == 61
      #expect(reducer.state.globalPosition == (allowed ? 10 : 0))
      #expect(reducer.armedSkipBoundary == (allowed ? duration.map { $0 - 20 } : nil))
    }
  }

  @Test func aLandingTickEndsIntroPositioningWithoutTheSeekCompletion() throws {
    var reducer = try loaded()
    _ = reducer.handle(.ready(generation: 1), now: 0)
    let early = reducer.handle(.positionUpdated(generation: 1, localOffset: 0), now: 0)
    #expect(!early.effects.contains(.play))
    #expect(reducer.state.phase == .seeking)
    let landed = reducer.handle(.positionUpdated(generation: 1, localOffset: 10), now: 0)
    #expect(landed.effects.contains(.play))
    #expect(reducer.state.globalPosition == 10)
    let late = reducer.introPositioned(generation: 1, landed: true, now: 1)
    #expect(late.effects.isEmpty && late.progressEvents.isEmpty)
    #expect(reducer.armedSkipBoundary == 80)
  }

  @Test func seekingBackIntoTheIntroForgetsItsFloor() throws {
    var reducer = PlayerReducer(now: 0)
    var item = try PlayerItem(
      id: "show", episodeID: "episode",
      timeline: PlaybackTimeline(tracks: [PlaybackTrack(index: 0, duration: 100)]), isStreaming: false)
    item.podcastCuts = PodcastCuts(intro: 10, outro: 20, automaticStart: true)
    _ = reducer.handle(.load(item: item, initialGlobalPosition: 0, rate: 1), now: 0)
    let ad = PlayerSkipRange(start: 5, end: 15, endsItem: false)
    _ = reducer.handle(.setSkipRanges(itemID: "show", episodeID: "episode", ranges: [ad]), now: 0)
    _ = reducer.handle(.durationObserved(generation: 1, localDuration: 100), now: 0)
    _ = reducer.handle(.ready(generation: 1), now: 0)
    _ = reducer.introPositioned(generation: 1, landed: true, now: 0)
    #expect(reducer.state.globalPosition == 10)
    _ = reducer.handle(.seek(toGlobalOffset: 2), now: 1)
    _ = reducer.handle(.ready(generation: 1), now: 1)
    _ = reducer.handle(.play, now: 1)
    _ = reducer.handle(.positionUpdated(generation: 1, localOffset: 3), now: 2)
    let skip = reducer.handle(.positionUpdated(generation: 1, localOffset: 5), now: 4)
    #expect(skip.progressEvents.last?.skippedRange == ad)
  }
}
