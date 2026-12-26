import Foundation
import Testing

/// A download that finishes while its title streams, against everything a listener can do meanwhile.
///
/// Real: the playback model, player controller and reducer, session coordinator, outbox, download
/// coordinator, stores, files and database observations, and the hand-removal wrapper. Simulated:
/// the audio engine, the server, the transfer service, the clock, and the two connections only the
/// App makes (`GatedPlaybackSyncing` hands the engine its addresses, and the wrapper's close calls
/// the model).
///
/// Not covered: closing in the background, so a move made while such a session is opened again.
///
/// Every run keeps to the histories that caught a bug, a few seeds and two planted faults.
/// `WHIRR_PROMOTION_SIM_SEEDS` adds the rest.
@Suite("Download promotion simulator")
struct DownloadPromotionSimulatorTests {
  struct Directed: Sendable, CustomTestStringConvertible {
    let name: String
    let events: [PromotionEvent]
    /// What the history must reach, or it proves nothing.
    var reaches: [String] = ["file opened"]
    var testDescription: String { name }
  }

  private static let streaming: [PromotionEvent] = [.play(.a), .audioReady, .listen(30)]

  static let serial: [Directed] = [
    Directed(
      name: "the download finishes, then the title plays",
      events: [.finishDownload(.a), .play(.a), .audioReady, .listen(30)],
      reaches: ["file opened", "opened offline"]),
    Directed(
      name: "the title plays, then the download finishes",
      events: streaming + [.finishDownload(.a), .audioReady, .listen(30)],
      reaches: ["download finished", "file opened", "opened offline"]),
    Directed(
      name: "a pause before the download finishes",
      events: streaming + [.pause, .finishDownload(.a), .audioReady, .resume, .listen(20)]),
    Directed(
      name: "a stall before the download finishes",
      events: streaming + [.stall, .finishDownload(.a), .audioReady, .resume, .listen(20)],
      reaches: ["stall", "file opened"]),
    Directed(
      name: "a seek before the download finishes",
      events: streaming + [.seek(150), .finishDownload(.a), .audioReady, .audioReady, .listen(20)]),
    Directed(
      name: "another title's download finishes",
      events: streaming + [.finishDownload(.b), .listen(20)], reaches: ["other download finished"]),
    Directed(
      name: "a removal closes the title playing from its files",
      events: streaming + [.finishDownload(.a), .audioReady, .listen(20), .removeDownload(.a), .play(.a), .audioReady],
      reaches: ["closed by removal", "file opened"]),
    Directed(
      name: "a removal while a seek delays the switch",
      events: streaming
        + [.hold(.afterSessionChanges), .finishDownload(.a), .seek(50), .release, .removeDownload(.a), .audioReady]
        + [.play(.a), .audioReady, .listen(80), .audioReady, .listen(20)],
      reaches: ["seek while held afterSessionChanges", "closed by removal", "track boundary"]),
  ]

  /// One competing action at a time, under a switch held at each point.
  static let held: [Directed] = PromotionHoldPoint.allCases.flatMap { point -> [Directed] in
    let competing: [(name: String, events: [PromotionEvent])] = [
      ("pause", [.pause]), ("seek", [.seek(150)]), ("track boundary", [.listen(30)]), ("stall", [.stall]),
      ("stall in a seek or load", [.seek(60), .stall]), ("repeated notice", [.repeatNotice(.a)]),
      ("play another", [.play(.b)]), ("removal", [.removeDownload(.a)]),
      ("resume", [.pause, .resume]),
    ]
    return competing.map { name, events in
      Directed(
        name: "\(name) while held \(point)",
        events: streaming + (name == "track boundary" ? [.listen(50)] : [])
          + [.hold(point), .finishDownload(.a)] + events
          + [.release, .audioReady, .audioReady, .listen(20)],
        reaches: ["\(name) while held \(point)"])
    }
  }

  private static let caughtABug: Set<String> = [
    "a removal while a seek delays the switch",
    "stall in a seek or load while held \(PromotionHoldPoint.afterSessionChanges)",
    "track boundary while held \(PromotionHoldPoint.beforeSessionChanges)",
  ]

  @Test(arguments: (serial + held).filter { caughtABug.contains($0.name) })
  func historyThatCaughtABugKeepsEveryRule(_ history: Directed) async throws {
    let result = try await PromotionSimulation.run(PromotionScenario(events: history.events))
    #expect(result.failure == nil, "\(result.report)")
    for what in history.reaches { #expect(result.counts[what, default: 0] > 0, "never reached \(what)") }
  }

  @Test(.enabled(if: PromotionSeedHunt.isRequested), arguments: serial + held)
  func directedHistoryKeepsEveryRuleAndRunsTheSameTwice(_ history: Directed) async throws {
    let first = try await PromotionSimulation.run(PromotionScenario(events: history.events))
    #expect(first.failure == nil, "\(first.report)")
    for what in history.reaches { #expect(first.counts[what, default: 0] > 0, "never reached \(what)") }
    let second = try await PromotionSimulation.run(PromotionScenario(events: history.events))
    #expect(second.ranTheSame(as: first), "the same history must run the same way twice")
  }

  /// The final state looks paused, so only the engine's own record shows it.
  @Test func aPlayLeftOverFromBeforeAPauseIsCaught() async throws {
    let history = PromotionScenario(
      events: Self.streaming + [.pause, .finishDownload(.a), .audioReady])
    let faulty = try await PromotionSimulation.run(history, plantedFault: .stalePlay)
    #expect(faulty.failure?.rule == .aPauseIsNeverUndone, "\(faulty.report)")
    #expect(try await PromotionSimulation.run(history).failure == nil)
  }

  /// One title waits behind another's held switch when its own download is removed.
  @Test func aRemovalThatOverlooksATitleWaitingToStartIsCaught() async throws {
    let history = PromotionScenario(
      events: [.finishDownload(.a), .play(.b), .audioReady, .listen(30), .hold(.beforeSessionChanges)]
        + [.finishDownload(.b), .play(.a), .removeDownload(.a), .release, .audioReady])
    let faulty = try await PromotionSimulation.run(history, plantedFault: .removalOverlooksAWaitingStart)
    #expect(faulty.failure?.rule == .noDeletedFileIsOpened, "\(faulty.report)")
    let result = try await PromotionSimulation.run(history)
    #expect(result.failure == nil, "\(result.report)")
    #expect(result.counts["other removal while held beforeSessionChanges", default: 0] > 0)
  }

  @Test func ordinarySeedsKeepEveryRule() async throws {
    for seed in UInt64(1)...3 {
      let result = try await PromotionSimulation.run(PromotionScenario(seed: seed))
      #expect(result.failure == nil, "seed \(seed) \(result.report)")
    }
  }

  @Test(.enabled(if: PromotionSeedHunt.isRequested), .timeLimit(.minutes(60)))
  func seedHunt() async throws {
    let failures = try await PromotionSeedHunt.run()
    #expect(failures.isEmpty, "\(failures.joined(separator: "\n\n"))")
  }
}
