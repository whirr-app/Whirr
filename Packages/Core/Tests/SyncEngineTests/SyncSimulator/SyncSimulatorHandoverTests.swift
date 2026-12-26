import Testing

/// The first phone and the Watch asking each other to pause, in histories written by hand.
@Suite("Sync simulator, handover")
struct SyncSimulatorHandoverTests {
  struct History: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let events: [SimulatedEvent]
    /// Where the server has the first book at the end. Nil when both played it at once.
    let place: Double?
  }

  static let histories: [History] = [
    History(
      testDescription: "Play on the Watch while the phone plays",
      events: [.listen(0, seconds: 300), .watch(.listen(seconds: 100)), .settle], place: 400),
    History(
      testDescription: "Play on the phone while the Watch plays",
      events: [.watch(.listen(seconds: 300)), .listen(0, seconds: 100), .settle], place: 400),
    History(
      testDescription: "Play on the phone after a pull brought an older place from the Watch, which still plays",
      events: [.watch(.listen(seconds: 900)), .pull(0), .listen(0, seconds: 60), .settle], place: 960),
    History(
      testDescription: "there and back again",
      events: [
        .listen(0, seconds: 100), .watch(.listen(seconds: 100)), .listen(0, seconds: 100),
        .watch(.listen(seconds: 100)), .settle,
      ], place: 400),
    History(
      testDescription: "Play on a phone that was paused before the Watch took over",
      events: [
        .listen(0, seconds: 100), .pause(0), .wait(seconds: 130), .watch(.listen(seconds: 200)), .watch(.pause),
        .wait(seconds: 130), .listen(0, seconds: 50), .settle,
      ], place: 350),
    History(
      testDescription: "a Watch without the server tells the phone where it was",
      events: [
        .watch(.goOffline), .watch(.listen(seconds: 300)), .watch(.close), .wait(seconds: 130),
        .listen(0, seconds: 60), .settle,
      ], place: 360),
    History(
      testDescription: "out of range of each other, and both have the server",
      events: [
        .link(.apart), .watch(.listen(seconds: 300)), .watch(.close), .wait(seconds: 130), .pull(0),
        .listen(0, seconds: 60), .settle,
      ], place: 360),
    History(
      testDescription: "the request to pause is lost",
      events: [.listen(0, seconds: 300), .link(.next(.lost)), .watch(.listen(seconds: 100)), .settle], place: nil),
    History(
      testDescription: "the answer comes after the Watch has given up",
      events: [.listen(0, seconds: 300), .link(.next(.answeredLate)), .watch(.listen(seconds: 100)), .settle],
      place: nil),
    History(
      testDescription: "the request to pause arrives a minute later",
      events: [.listen(0, seconds: 300), .link(.next(.delayed(seconds: 60))), .watch(.listen(seconds: 100)), .settle],
      place: nil),
  ]

  @Test(arguments: histories, [false, true])
  func historyKeepsEveryRule(_ history: History, isDownloaded: Bool) async throws {
    let scenario = SimulatedScenario(
      downloaded: [isDownloaded], events: history.events, hasWatch: true, hasLink: true)
    let result = try await SyncSimulation.run(scenario)
    #expect(result.failure == nil, "\(result.report)")
    if let place = history.place {
      #expect(abs((result.places.first ?? -1) - place) <= 8, "\(result.places)\n\(result.report)")
    }
  }

  /// The Watch app is closed by then, so only what it said when it paused can tell the phone.
  @Test(arguments: [SimulatedWatchEvent.pause, .close])
  func aDownloadedStartContinuesFromAWatchThatHasStopped(_ stop: SimulatedWatchEvent) async throws {
    let scenario = SimulatedScenario(
      downloaded: [true],
      events: [
        .listen(0, seconds: 100), .pause(0), .wait(seconds: 130), .watch(.listen(seconds: 1_800)), .watch(stop),
        .wait(seconds: 130), .listen(0, seconds: 50), .settle,
      ], hasWatch: true, hasLink: true)
    let result = try await SyncSimulation.run(scenario)
    #expect(result.failure == nil, "\(result.report)")
    #expect(result.exemptions[.reportSaysNothing] == nil, "\(result.report)")
    #expect(abs((result.places.first ?? -1) - 1_950) <= 8, "\(result.places)\n\(result.report)")
  }

  /// The report holds one title. The phone has not fetched, so it has no way to know about the first.
  @Test func aDownloadedStartMissesATitleTheWatchPlayedBeforeItsLast() async throws {
    let scenario = SimulatedScenario(
      downloaded: [true],
      events: [
        .listen(0, seconds: 100), .pause(0), .wait(seconds: 130), .watch(.listen(seconds: 1_800)),
        .watch(.listen(seconds: 200, book: 2)), .watch(.close), .wait(seconds: 130), .listen(0, seconds: 50), .settle,
      ], hasWatch: true, hasLink: true)
    let result = try await SyncSimulation.run(scenario)
    #expect(result.failure == nil, "\(result.report)")
    #expect(result.exemptions[.reportSaysNothing] == 1, "\(result.report)")
  }

  /// HND-R3 counts this one and does not fail it.
  @Test func anOldRequestThatStopsANewerPlayIsCounted() async throws {
    let scenario = SimulatedScenario(
      downloaded: [false],
      events: [
        .listen(0, seconds: 100), .link(.next(.delayed(seconds: 60))), .watch(.listen(seconds: 10)), .watch(.close),
        .pause(0), .listen(0, seconds: 200), .settle,
      ], hasWatch: true, hasLink: true)
    let result = try await SyncSimulation.run(scenario)
    #expect(result.failure == nil, "\(result.report)")
    #expect(result.exemptions[.nothingStopsByItself] == 1, "\(result.report)")
  }

  /// Nobody could say which place is right once both have played it at once.
  @Test(arguments: [SimulatedLinkEvent.next(.lost), .apart])
  func eitherPlaceIsRightAfterBothPlayedAtOnce(_ fault: SimulatedLinkEvent) async throws {
    let scenario = SimulatedScenario(
      downloaded: [false],
      events: [
        .watch(.listen(seconds: 60)), .link(fault), .listen(0, seconds: 20), .link(.together), .switchTo(0, book: 2),
        .watch(.listen(seconds: 0)),
      ], hasWatch: true, hasLink: true)
    let result = try await SyncSimulation.run(scenario)
    #expect(result.failure == nil, "\(result.report)")
    #expect(result.exemptions[.startsWhereLastHeard] == 1, "\(result.report)")
  }

  /// The phone has never fetched a row for this title, so it cannot tell a finish from a lost place.
  @Test func aStartThatAsksItsListenerIsCounted() async throws {
    let scenario = SimulatedScenario(
      downloaded: [false],
      events: [
        .watch(.listen(seconds: 0)), .watch(.seek(to: 6_595)), .listen(0, seconds: 3), .watch(.listen(seconds: 599)),
        .listen(0, seconds: 0),
      ], hasWatch: true, hasLink: true)
    let result = try await SyncSimulation.run(scenario)
    #expect(result.failure == nil, "\(result.report)")
    #expect(result.exemptions[.startsWhereLastHeard] == 1, "\(result.report)")
  }

  /// A few seeds in every run. `WHIRR_SIM_MEDIA=handover` hunts through more.
  @Test(arguments: SimulatorEffort.seeds(1...20, everyday: 3))
  func seedKeepsEveryRule(_ seed: UInt64) async throws {
    let result = try await SyncSimulation.run(SimulatedScenario(handoverSeed: seed))
    #expect(result.failure == nil, "\(result.report)")
  }

  @Test func theSameHistoryRunsTheSameWayTwice() async throws {
    let scenario = SimulatedScenario(handoverSeed: 1)
    #expect(try await SyncSimulation.run(scenario) == SyncSimulation.run(scenario))
  }
}
