import Testing

@testable import PlayerCore

/// Fixed histories through the simulator, and proof that its rules can fail.
@MainActor
@Suite(.timeLimit(.minutes(5))) struct PlayerSimulatorTests {
  private func expectClean(_ scenario: PlayerScenario, sourceLocation: SourceLocation = #_sourceLocation) async {
    let result = await PlayerSimulation.run(scenario)
    #expect(result.failure == nil, "\(result.report)", sourceLocation: sourceLocation)
  }

  @Test(arguments: [false, true]) func aBookPlaysThroughItsFilesAndEnds(isStreamed: Bool) async {
    await expectClean(
      PlayerScenario(
        isStreamed: isStreamed,
        events: [.start(0, at: 0), .wait(milliseconds: 605_000), .settle]))
  }

  @Test(arguments: [false, true]) func pausingMovingAndResuming(isStreamed: Bool) async {
    await expectClean(
      PlayerScenario(
        isStreamed: isStreamed,
        events: [
          .start(0, at: 30), .wait(milliseconds: 5200), .pause, .wait(milliseconds: 60_000), .play,
          .wait(milliseconds: 4000), .skip(by: 30), .wait(milliseconds: 3000), .seek(to: 300),
          .wait(milliseconds: 3000), .previousChapter, .wait(milliseconds: 1000), .speed(percent: 150),
          .wait(milliseconds: 10_000), .settle,
        ]))
  }

  @Test func aStreamSurvivesTheNetworkGoing() async {
    await expectClean(
      PlayerScenario(
        isStreamed: true,
        events: [
          .start(3, at: 0), .wait(milliseconds: 8000), .networkLost, .wait(milliseconds: 15_000), .networkBack,
          .wait(milliseconds: 5000), .networkLost, .wait(milliseconds: 60_000), .networkBack, .play, .settle,
        ]))
  }

  @Test func aSleepTimerStopsTheNextEpisode() async {
    await expectClean(
      PlayerScenario(
        advances: true, restartsSleepTimer: true,
        events: [
          .start(0, at: 590), .sleepIn(seconds: 60), .wait(milliseconds: 70_000), .play, .wait(milliseconds: 5000),
          .cancelSleep, .settle,
        ]))
  }

  @Test func anInterruptionResumes() async {
    await expectClean(
      PlayerScenario(events: [
        .start(3, at: 50), .wait(milliseconds: 4000), .interruptionBegins, .wait(milliseconds: 30_000),
        .interruptionEnds(resume: true), .wait(milliseconds: 4000), .outputLost, .settle,
      ]))
  }

  @Test func aPodcastSkipsItsAdsAndPauses() async {
    await expectClean(
      PlayerScenario(
        ads: .withLoad, trim: .withLoad, outro: 20,
        events: [.start(1, at: 0), .wait(milliseconds: 300_000), .settle]))
  }

  /// Moving back in the instant a file's audio runs out, before the player hears of it. The file has
  /// left the queue, so without a reload a title's last file falls silent, and any other is followed
  /// by the next file while the player shows the place asked for.
  @Test(arguments: [PlayerEvent.start(3, at: 359), .start(0, at: 199)])
  func movingBackAsTheAudioRunsOutIsHeard(start: PlayerEvent) async {
    await expectClean(
      PlayerScenario(events: [
        start, .wait(milliseconds: 900), .hitch(milliseconds: 400), .wait(milliseconds: 250),
        .seek(to: 100), .wait(milliseconds: 5000), .settle,
      ]))
  }

  @Test func aLostPauseIsCaught() async {
    let scenario = PlayerScenario(events: [.start(0, at: 0), .wait(milliseconds: 2000), .pause, .settle])
    let result = await PlayerSimulation.run(scenario, fault: .pausesAreLost)
    #expect(result.failure?.rule == .silenceIsKept)
  }

  @Test func oneSeedRunsOneWay() async {
    for seed in 1...20 as ClosedRange<UInt64> {
      let scenario = PlayerScenario(seed: seed)
      let first = await PlayerSimulation.run(scenario)
      let second = await PlayerSimulation.run(scenario)
      #expect(first == second)
    }
  }
}

/// The long hunt, asked for by name (`PlayerSeedHunt`).
@MainActor
@Suite struct PlayerSeedHuntTests {
  @Test(.enabled(if: PlayerSeedHunt.isRequested)) func hunt() async {
    #expect(await PlayerSeedHunt.run() == 0)
  }
}
