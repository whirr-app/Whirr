import Foundation
import Testing

/// The downloads simulator over hand-written histories.
@Suite("Downloads simulator")
struct DownloadSimulatorTests {
  static let histories: [DownloadScenario] = [
    // Two downloads, one failure that is retried and one that is not.
    DownloadScenario(events: [
      .act(.download(.book1)), .act(.download(.episode1)), .transfer(0, .finishes),
      .transfer(0, .failsWith(code: NSURLErrorTimedOut)), .transfer(0, .answers(status: 404)),
      .transfer(0, .finishes), .settle,
    ]),
    // Pause, remove and ask again.
    DownloadScenario(events: [
      .act(.download(.book1)), .act(.pause(.book1)), .act(.download(.book2)), .act(.remove(.book1)),
      .act(.download(.book1)), .transfer(0, .finishes), .act(.remove(.book2)), .settle,
    ]),
    // A transfer that finishes while the app is dead, and one the listener's swipe cancels.
    DownloadScenario(events: [
      .act(.download(.book1)), .quit, .transfer(0, .finishes), .launch(handled: 1, first: nil),
      .act(.download(.book2)), .forceQuit, .launch(handled: 0, first: .download(.book3)), .settle,
    ]),
    // Wi-Fi only, then low space.
    DownloadScenario(events: [
      .act(.download(.book1)), .network(.mobile), .allowMobileData(true), .transfer(0, .finishes),
      .allowMobileData(false), .lowSpace(true), .act(.download(.episode2)), .network(.wifi),
      .lowSpace(false), .settle,
    ]),
    // Expired tokens, a lost session and signing in.
    DownloadScenario(events: [
      .act(.download(.book1)), .expireToken, .transfer(0, .finishes), .transfer(0, .finishes), .endSession,
      .transfer(0, .finishes), .act(.download(.book2)), .signIn, .settle,
    ]),
    // A death while a finished file is being put away.
    DownloadScenario(events: [
      .act(.download(.book2)), .dieAt(crossing: 1, after: false), .transfer(0, .finishes),
      .launch(handled: 0, first: nil), .settle,
    ]),
    // Paused while its token is renewed.
    DownloadScenario(events: [
      .serverIsUp(false), .act(.download(.episode1)), .expireToken, .serverIsUp(true),
      .during(.refresh, .pause(.episode1)), .transfer(0, .finishes),
      .act(.resume(.episode1)), .settle,
    ]),
    // Two are refused at once, and one is paused before the app hears.
    DownloadScenario(events: [
      .serverIsUp(false), .act(.download(.episode2)), .act(.download(.episode1)), .expireToken, .serverIsUp(true),
      .holdCallbacks, .transfer(0, .finishes), .transfer(0, .finishes), .act(.pause(.episode1)), .deliver,
      .act(.resume(.episode1)), .settle,
    ]),
    // A new episode downloaded by hand and removed, with the show's automatic downloads on.
    DownloadScenario(events: [
      .downloadNewEpisodes(keep: 0), .network(.mobile), .publish(.episode1), .act(.download(.episode1)),
      .act(.remove(.episode1)), .settle,
    ]),
    // The app dies after the system has suspended the transfer and before the pause is recorded.
    DownloadScenario(events: [
      .act(.download(.episode1)), .dieAt(crossing: 1, after: true), .act(.pause(.episode1)), .settle,
    ]),
    // The next book in a series, already downloaded by hand, then removed.
    DownloadScenario(events: [
      .act(.download(.book2)), .transfer(0, .finishes), .act(.remove(.book2)), .listen(.book1), .settle,
    ]),
    // A new episode a smart list fetched and let go of is still the show's to fetch.
    DownloadScenario(events: [
      .network(.mobile), .downloadNewEpisodes(keep: 0), .publish(.episode1), .smartList(true), .network(.wifi),
      .transfer(0, .finishes), .smartList(false), .settle,
    ]),
    // A new episode the show fetched, removed, then shown again on Home.
    DownloadScenario(events: [
      .downloadNewEpisodes(keep: 0), .publish(.episode1), .transfer(0, .finishes), .act(.remove(.episode1)),
      .foreground, .settle,
    ]),
  ]

  @Test(arguments: histories.indices) func handWrittenHistoryKeepsEveryRule(_ index: Int) async throws {
    let result = try await DownloadSimulation.run(Self.histories[index])
    if ProcessInfo.processInfo.environment["WHIRR_DOWNLOAD_SIM_PRINT"] != nil {
      print("TRACE \(index)\n\(result.report)\nEND")
    }
    #expect(result.failure == nil, "\(result.report)")
  }

  /// An app that forgets to cancel leaves a transfer running for a download that is gone.
  @Test func aLostCancelIsCaught() async throws {
    let scenario = DownloadScenario(events: [.act(.download(.book2)), .act(.remove(.book2)), .settle])
    let faulty = try await DownloadSimulation.run(scenario, fault: .dropsCancels)
    #expect(faulty.failure?.rule == .nothingIsLeftOver, "\(faulty.report)")
    #expect(try await DownloadSimulation.run(scenario).failure == nil)
  }

  @Test func theSameHistoryRunsTheSameWayTwice() async throws {
    for scenario in SimulatorEffort.isFull ? Self.histories[...] : Self.histories.prefix(2) {
      #expect(try await DownloadSimulation.run(scenario) == DownloadSimulation.run(scenario))
    }
  }

  @Test func aSeedRunsTheSameWayTwice() async throws {
    for seed in SimulatorEffort.seeds(1...5, everyday: 1) {
      let scenario = DownloadScenario(seed: seed)
      #expect(try await DownloadSimulation.run(scenario) == DownloadSimulation.run(scenario))
    }
  }

  /// Not part of an ordinary run: `DownloadSeedHunt` says how to ask for it.
  @Test(.enabled(if: DownloadSeedHunt.isRequested), .timeLimit(.minutes(600)))
  func everySeedKeepsEveryRule() async throws {
    let failures = try await DownloadSeedHunt.run()
    #expect(failures.isEmpty, "\(failures.joined(separator: "\n\n"))")
  }
}
