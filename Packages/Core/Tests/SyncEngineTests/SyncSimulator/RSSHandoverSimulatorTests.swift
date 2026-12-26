import Foundation
import Testing

/// An RSS episode passed between a phone and a Watch. Hunt with
/// `WHIRR_RSS_HANDOVER_SEEDS=1-1000 swift test --filter RSSHandoverSimulatorTests`.
@Suite("RSS handover simulator", .timeLimit(.minutes(5)))
struct RSSHandoverSimulatorTests {
  struct History: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let events: [RSSHandoverEvent]
  }

  private static let sentAndHeard: [RSSHandoverEvent] = [
    .send, .listen(.phone, seconds: 300), .pause(.phone), .wait(seconds: 600), .listen(.watch, seconds: 300),
  ]

  static let histories: [History] = [
    History(
      testDescription: "Play on a paused phone while the Watch plays",
      events: sentAndHeard + [.listen(.phone, seconds: 30)]),
    History(
      testDescription: "Play on a paused phone after the Watch paused",
      events: sentAndHeard + [.pause(.watch), .wait(seconds: 600), .listen(.phone, seconds: 30)]),
    History(
      testDescription: "a skip on the paused phone after the Watch was heard",
      events: sentAndHeard + [
        .pause(.watch), .wait(seconds: 600), .seek(.phone, to: 2_400), .wait(seconds: 600),
        .listen(.phone, seconds: 30),
      ]),
    History(
      testDescription: "the phone's app closes after the Watch was heard",
      events: sentAndHeard + [.pause(.watch), .relaunch(.phone)]),
    History(
      testDescription: "Play on a paused Watch after the phone was heard",
      events: sentAndHeard + [
        .pause(.watch), .wait(seconds: 600), .listen(.phone, seconds: 900), .pause(.phone),
        .wait(seconds: 600), .listen(.watch, seconds: 30),
      ]),
    History(
      testDescription: "a reset on the phone while the Watch is paused",
      events: sentAndHeard + [
        .pause(.watch), .wait(seconds: 600), .reset, .wait(seconds: 600), .listen(.watch, seconds: 30),
      ]),
    History(
      testDescription: "a skip on the paused Watch after the phone was heard",
      events: sentAndHeard + [
        .pause(.watch), .wait(seconds: 600), .listen(.phone, seconds: 900), .pause(.phone),
        .wait(seconds: 600), .seek(.watch, to: 2_400), .wait(seconds: 600), .listen(.watch, seconds: 30),
      ]),
    History(
      testDescription: "the paused phone is closed before the Watch's listen arrives",
      events: [
        .send, .listen(.phone, seconds: 300), .pause(.phone), .wait(seconds: 600), .disconnect,
        .listen(.watch, seconds: 600), .close(.watch), .wait(seconds: 600), .close(.phone),
        .wait(seconds: 600), .connect, .listen(.phone, seconds: 30),
      ]),
    History(
      testDescription: "a finish on the Watch, sent again and played",
      events: [
        .send, .listen(.watch, seconds: 100), .seek(.watch, to: 3_540), .listen(.watch, seconds: 100),
        .wait(seconds: 600), .send, .listen(.watch, seconds: 100), .close(.watch), .wait(seconds: 600),
        .listen(.phone, seconds: 30),
      ]),
    History(
      testDescription: "the Watch is heard with no phone near",
      events: [
        .send, .disconnect, .listen(.watch, seconds: 500), .close(.watch), .wait(seconds: 600), .connect,
        .listen(.phone, seconds: 30),
      ]),
  ]

  @Test("a hand-written history keeps every rule", arguments: histories)
  func historiesKeepEveryRule(_ history: History) async throws {
    let result = try await RSSHandoverSimulation.run(RSSHandoverScenario(events: history.events))
    #expect(result.failure == nil, "\(result.trace.joined(separator: "\n"))")
  }

  private static var seeds: ClosedRange<UInt64> {
    let bounds = (ProcessInfo.processInfo.environment["WHIRR_RSS_HANDOVER_SEEDS"] ?? "")
      .split(separator: "-").compactMap { UInt64($0) }
    guard bounds.count == 2, bounds[0] <= bounds[1] else { return 1...40 }
    return bounds[0]...bounds[1]
  }

  /// Four histories at a time. Each has its own clock, database and folder.
  private static func results() async throws -> [(UInt64, RSSHandoverSimulation.Result)] {
    let width = 4
    return try await withThrowingTaskGroup(of: [(UInt64, RSSHandoverSimulation.Result)].self) { group in
      for lane in 0..<width {
        group.addTask {
          var results: [(UInt64, RSSHandoverSimulation.Result)] = []
          for seed in seeds where Int(seed) % width == lane {
            results.append((seed, try await RSSHandoverSimulation.run(RSSHandoverScenario(seed: seed))))
          }
          return results
        }
      }
      return try await group.reduce(into: []) { $0 += $1 }.sorted { $0.0 < $1.0 }
    }
  }

  @Test("random histories keep every rule")
  func seedsKeepEveryRule() async throws {
    var totals = (starts: 0, ties: 0, unsent: 0, failed: 0)
    for (seed, result) in try await Self.results() {
      totals.starts += result.starts
      totals.ties += result.ties
      totals.unsent += result.unsent
      guard let failure = result.failure else { continue }
      totals.failed += 1
      let shrunk = try await RSSHandoverScenario(seed: seed).shrunk(keeping: failure.rule)
      let small = try await RSSHandoverSimulation.run(shrunk)
      Issue.record(
        "seed \(seed) \(failure.rule.rawValue): \(small.failure?.detail ?? "")\n\(small.trace.joined(separator: "\n"))")
    }
    print("RSS handover \(Self.seeds): \(totals)")
    #expect(totals.starts > 0)
  }
}
