import Foundation
import Testing

/// The simulator over hand-written histories.
@Suite("Sync simulator")
struct SyncSimulatorTests {
  /// Two devices, an offline stretch, a gap of hours, a lost reply, a reset and a finish.
  static let handWritten = SimulatedScenario(
    downloaded: [false, true],
    events: [
      .listen(0, seconds: 300),
      .pause(0),
      .settle,
      .goOffline(1),
      .listen(1, seconds: 120),
      .stop(1),
      .wait(seconds: 7200),
      .comeOnline(1),
      .fail(0, .sync, .replyLost),
      .listen(0, seconds: 60),
      .stop(0),
      .settle,
      .reset(1),
      .settle,
      .goOffline(0),
      .markFinished(0),
      .wait(seconds: 7200),
      .settle,
    ])

  @Test func handWrittenHistoryKeepsEveryRule() async throws {
    let result = try await SyncSimulation.run(Self.handWritten)
    #expect(result.failure == nil, "\(result.report)")
  }

  @Test(arguments: SimulatedHistory.all) func historyNeedingOneGuardKeepsEveryRule(_ history: SimulatedHistory)
    async throws
  {
    let result = try await SyncSimulation.run(history.scenario)
    if ProcessInfo.processInfo.environment["WHIRR_SIM_PRINT"] != nil {
      print("TRACE \(history)\n\(result.report)\nEND")
    }
    #expect(result.failure == nil, "\(result.report)")
  }

  @Test func aRelaunchBringsNoSignalBack() async throws {
    let events: [SimulatedEvent] = [.goOffline(0), .listen(0, seconds: 60), .stop(0), .relaunch(0)]
    let result = try await SyncSimulation.run(SimulatedScenario(downloaded: [true], events: events))
    // The first launch had a signal, so only what follows the relaunch counts.
    let relaunched = try #require(result.trace.firstIndex { $0.contains("relaunch(0)") })
    let requests = result.trace[relaunched...].filter { $0.contains("->") }
    #expect(requests.isEmpty == false && requests.allSatisfy { $0.contains("never arrived") }, "\(result.report)")
  }

  /// The process ends once, at that request, and what it had saved is still sent.
  @Test(arguments: [true, false]) func aKillDuringARequestEndsTheProcess(arrives: Bool) async throws {
    let result = try await SyncSimulation.run(
      SimulatedScenario(
        downloaded: [false],
        events: [.fail(0, .sync, .killed(arrives: arrives)), .listen(0, seconds: 30), .settle]))
    #expect(result.failure == nil, "\(result.report)")
    #expect(result.trace.count { $0.contains("was killed") } == 1, "\(result.report)")
  }

  /// One device plays both books in turn, and each keeps its own place on the server.
  @Test func aSwitchOfBookKeepsBothPlaces() async throws {
    let result = try await SyncSimulation.run(Self.switching)
    #expect(result.failure == nil, "\(result.report)")
    #expect(result.switches == 2, "\(result.report)")
    let places = result.places
    #expect(places.count == 2 && abs(places[0] - 90) < 5 && abs(places[1] - 40) < 5, "\(places)\n\(result.report)")
  }

  /// The first book's sitting ends at the switch, so what is heard afterwards is a new one, and the book
  /// that never started has no place.
  @Test func aSwitchToABookThatCannotStartStopsTheOnePlaying() async throws {
    let history = try #require(SimulatedHistory.all.first { $0.description.contains("a book that cannot start") })
    let result = try await SyncSimulation.run(history.scenario)
    let switched = try #require(result.trace.firstIndex { $0.contains("switchTo(0, book: 2)") })
    let listened = try #require(result.trace[switched...].firstIndex { $0.contains("listen(0") })
    let uploads = result.trace[listened...].filter { $0.contains("local-all") && $0.contains("never arrived") }
    #expect(uploads.isEmpty == false && uploads.allSatisfy { $0.contains("device-0-session-2") }, "\(result.report)")
    #expect(result.places.last == 0, "\(result.places)\n\(result.report)")
  }

  /// The rules for two books see a server that gives one the other's place as it opens, or while the
  /// other plays. The second leaves the first book wrong with nothing playing it.
  @Test func aServerThatMixesUpBooksIsCaught() async throws {
    let opened = try await SyncSimulation.run(Self.switching, fault: .mixesUpBooks)
    #expect(opened.failure?.rule == .playStartsWhereShown, "\(opened.report)")
    let left = SimulatedScenario(
      downloaded: [false], events: [.listen(0, seconds: 60), .switchTo(0, book: 2), .listen(0, seconds: 30), .settle])
    let moved = try await SyncSimulation.run(left, fault: .movesTheBookBefore)
    #expect(moved.failure?.rule == .oldPlacesStayGone, "\(moved.report)")
    #expect(moved.failure?.detail.contains("book-1") == true, "\(moved.report)")
    #expect(try await SyncSimulation.run(left).failure == nil)
  }

  private static let switching = SimulatedScenario(
    downloaded: [false],
    events: [
      .listen(0, seconds: 60), .switchTo(0, book: 2), .listen(0, seconds: 40), .switchTo(0, book: 1),
      .listen(0, seconds: 30), .settle,
    ])

  /// Settling twice gives the offline device no news, so what excused it the first time still does.
  @Test func anUnsentResetIsExcusedUntilTheDevicesAgree() async throws {
    let result = try await SyncSimulation.run(
      SimulatedScenario(
        downloaded: [false, false],
        events: [.goOffline(1), .listen(0, seconds: 0), .reset(1), .settle, .settle]))
    #expect(result.failure == nil, "\(result.report)")
  }

  @Test func theSameScenarioRunsTheSameWayTwice() async throws {
    let scenario = SimulatedScenario(seed: 1)
    let first = try await SyncSimulation.run(scenario)
    let second = try await SyncSimulation.run(scenario)
    let difference = zip(first.trace, second.trace).first { $0 != $1 }
    #expect(first == second, "first difference: \(String(describing: difference))")
  }

  /// The planted fault needs a restart and then streamed listening, in that order, and nothing else.
  /// Fifteen seconds is when the first sync is sent.
  private static let countedTwice = SimulatedScenario(
    downloaded: [false], events: [.restartServer, .listen(0, seconds: 15)])

  @Test func aPlantedFailureRepeats() async throws {
    let first = try await SyncSimulation.run(Self.countedTwice, fault: .countsTwiceAfterRestart)
    #expect(first.failure?.rule == .neverCountedTwice, "\(first.report)")
    for _ in 1..<(SimulatorEffort.isFull ? 20 : 3) {
      #expect(try await SyncSimulation.run(Self.countedTwice, fault: .countsTwiceAfterRestart) == first)
    }
  }

  @Test(.enabled(if: SimulatorEffort.isFull)) func aPlantedFailureShrinksToItsCause() async throws {
    var long = Self.handWritten
    long.events.insert(.restartServer, at: 7)
    let shrunk = try await ScenarioShrinker {
      try await SyncSimulation.run($0, fault: .countsTwiceAfterRestart).failure?.rule == .neverCountedTwice
    }.shrink(long)
    #expect(shrunk == Self.countedTwice, "\(shrunk.source)")
  }

  /// Seeds chosen by `WHIRR_SIM_SEEDS`, shrunk when they fail and appended to the file
  /// `WHIRR_SIM_LOG` names. A hunt, not a gate: without the variable it does not run.
  @Test(.enabled(if: SeedHunt.isRequested), .timeLimit(.minutes(600)))
  func seedsKeepEveryRule() async throws {
    let failures = try await SeedHunt.run()
    #expect(failures.isEmpty, "\(failures.map(\.summary).joined(separator: "\n"))")
  }
}
