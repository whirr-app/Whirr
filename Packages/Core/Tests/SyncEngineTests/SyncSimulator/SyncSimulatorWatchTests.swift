import Testing

/// The Watch beside the phones, in histories written by hand. It talks to the server on its own.
@Suite("Sync simulator, Watch")
struct SyncSimulatorWatchTests {
  struct History: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let events: [SimulatedEvent]
    /// Where the server has the first book at the end.
    let place: Double
    var isFinished = false
  }

  private static let uploaded: [SimulatedEvent] = [.watch(.listen(seconds: 300)), .watch(.close), .wait(seconds: 700)]
  private static let playsAgain: [SimulatedEvent] = [.watch(.listen(seconds: 60)), .settle]

  static let histories: [History] = [
    History(
      testDescription: "a phone and a Watch take turns",
      events: uploaded + [.pull(0), .listen(0, seconds: 100), .stop(0), .wait(seconds: 700)] + playsAgain, place: 460),
    History(
      testDescription: "a reset on a phone, then Play on the Watch",
      events: uploaded + [.pull(0), .reset(0), .wait(seconds: 700)] + playsAgain, place: 60),
    History(
      testDescription: "a reset on a phone, then Play on a Watch that has restarted",
      events: uploaded + [.pull(0), .reset(0), .wait(seconds: 700), .watch(.relaunch)] + playsAgain, place: 60),
    History(
      testDescription: "a reset on a phone, and nobody plays it again",
      events: uploaded + [.pull(0), .reset(0), .settle], place: 0),
    History(
      testDescription: "another app puts the book back to its start",
      events: uploaded + [.stockClient(.position(0)), .wait(seconds: 700)] + playsAgain, place: 60),
    History(
      testDescription: "a reset does not take away listening the Watch has not sent",
      events: uploaded + [
        .watch(.goOffline), .watch(.listen(seconds: 100)), .watch(.close), .pull(0), .reset(0), .wait(seconds: 700),
      ] + playsAgain, place: 460),
    History(
      testDescription: "a Watch that cannot ask keeps its place",
      events: uploaded + [.pull(0), .reset(0), .watch(.goOffline), .wait(seconds: 700)] + playsAgain, place: 360),
    History(
      testDescription: "a book heard before another, then a restart with no signal",
      events: [
        .watch(.listen(seconds: 300)), .watch(.listen(seconds: 60, book: 2)), .watch(.close), .wait(seconds: 700),
        .watch(.goOffline), .watch(.relaunch), .watch(.listen(seconds: 60)), .watch(.close), .watch(.comeOnline),
        .settle,
      ], place: 360),
    History(
      testDescription: "a book heard on a phone, then a restart with no signal",
      events: [
        .listen(0, seconds: 300), .stop(0), .watch(.open), .wait(seconds: 700), .watch(.goOffline),
        .watch(.relaunch), .watch(.listen(seconds: 60)), .watch(.close), .watch(.comeOnline), .settle,
      ], place: 360),
    History(
      testDescription: "Play on a book still loaded on the Watch carries on, as on a phone",
      events: [
        .watch(.listen(seconds: 300)), .watch(.pause), .wait(seconds: 700), .pull(0), .reset(0), .wait(seconds: 700),
      ] + playsAgain, place: 360),
    History(
      testDescription: "a book finished on the Watch",
      events: [.watch(.listen(seconds: 5)), .watch(.seek(to: 7150)), .watch(.listen(seconds: 5)), .wait(seconds: 100)]
        + [.settle], place: 7200, isFinished: true),
    History(
      testDescription: "a whole book heard on the Watch before the server knew of it",
      events: [.watch(.goOffline), .watch(.listen(seconds: 7200)), .watch(.comeOnline), .settle],
      place: 7200, isFinished: true),
    History(
      testDescription: "a whole book heard on the Watch, with the first answer lost",
      events: [
        .watch(.goOffline), .watch(.listen(seconds: 7200)), .watch(.fail(.localAll, .replyLost)),
        .watch(.comeOnline), .wait(seconds: 100), .watch(.open), .settle,
      ], place: 7200, isFinished: true),
    History(
      testDescription: "skipping back on the Watch just after a pause",
      events: [
        .watch(.listen(seconds: 900)), .watch(.pause), .wait(seconds: 10), .watch(.seek(to: 200)), .wait(seconds: 5),
        .watch(.listen(seconds: 60)), .settle,
      ], place: 260),
    History(
      testDescription: "a book finished on the Watch and played again before it could be sent",
      events: [
        .watch(.goOffline), .watch(.listen(seconds: 5)), .watch(.seek(to: 7150)), .watch(.listen(seconds: 60)),
        .watch(.listen(seconds: 100)), .watch(.close), .watch(.comeOnline), .settle,
      ], place: 100),
  ]

  @Test(arguments: histories) func historyKeepsEveryRule(_ history: History) async throws {
    let scenario = SimulatedScenario(downloaded: [false], events: history.events, hasWatch: true)
    let result = try await SyncSimulation.run(scenario)
    #expect(result.failure == nil, "\(result.report)")
    #expect(abs((result.places.first ?? -1) - history.place) <= 6, "\(result.places)\n\(result.report)")
    #expect(result.finished.first == history.isFinished, "\(result.report)")
  }

  /// A few seeds in every run. `WHIRR_SIM_MEDIA=watch` hunts through more.
  @Test(arguments: SimulatorEffort.seeds(1...20, everyday: 3))
  func seedKeepsEveryRule(_ seed: UInt64) async throws {
    let result = try await SyncSimulation.run(SimulatedScenario(watchSeed: seed))
    #expect(result.failure == nil, "\(result.report)")
  }

  @Test func theSameHistoryRunsTheSameWayTwice() async throws {
    let history = try #require(Self.histories.first { $0.testDescription.contains("has not sent") })
    let scenario = SimulatedScenario(downloaded: [false], events: history.events, hasWatch: true)
    #expect(try await SyncSimulation.run(scenario) == SyncSimulation.run(scenario))
  }
}
