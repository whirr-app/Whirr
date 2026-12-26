import Foundation
import TestSupport

/// Runs a range of seeds, a few at a time, and reports each kind of failure once, shrunk.
enum SeedHunt {
  struct Failure: Sendable {
    let seed: UInt64
    let rule: SimulationRule
    let shrunk: SimulatedScenario
    let report: String

    var summary: String { "seed \(seed) \(report)\n\(shrunk.source)" }
  }

  private static let environment = ProcessInfo.processInfo.environment
  static var isRequested: Bool { environment["WHIRR_SIM_SEEDS"] != nil }

  /// One fewer than the on-disk scope cap, so the hunt never starves another suite.
  private static let width = Int(environment["WHIRR_SIM_WIDTH"] ?? "") ?? 3

  /// Ranges and single seeds, such as `1-1000` or `6,27,51`.
  private static var seeds: [UInt64] {
    (environment["WHIRR_SIM_SEEDS"] ?? "").split(separator: ",").flatMap { part -> [UInt64] in
      let bounds = part.split(separator: "-").compactMap { UInt64($0) }
      guard let first = bounds.first, let last = bounds.last, first <= last else { return [] }
      return Array(first...last)
    }
  }

  /// `WHIRR_SIM_MEDIA=reading` hunts among books that are read, `episodes` among podcast episodes,
  /// `watch` with a Watch beside the phones, and `handover` with a phone and a Watch that talk to each
  /// other. Audiobooks are the default.
  private static func scenario(_ seed: UInt64) -> SimulatedScenario {
    switch environment["WHIRR_SIM_MEDIA"] {
    case "reading": SimulatedScenario(readingSeed: seed)
    case "episodes": SimulatedScenario(episodeSeed: seed)
    case "watch": SimulatedScenario(watchSeed: seed)
    case "handover": SimulatedScenario(handoverSeed: seed)
    default: SimulatedScenario(seed: seed)
    }
  }

  static func run() async throws -> [Failure] {
    var seeds = Self.seeds.makeIterator()
    /// Stops starting seeds after this many failures, to see how soon a planted fault is found.
    let enough = Int(environment["WHIRR_SIM_STOP_AFTER"] ?? "") ?? .max
    let shrinks = Int(environment["WHIRR_SIM_SHRINKS"] ?? "") ?? 1
    let log = HuntLog(path: environment["WHIRR_SIM_LOG"])
    let began = Date()
    var failed: [(seed: UInt64, result: SimulationResult)] = []
    var exemptions: [SimulationRule: Int] = [:]
    var kills: [String: Int] = [:]
    var switches = 0

    var count = 0
    try await withThrowingTaskGroup(of: (UInt64, SimulationResult).self) { group in
      func startNext() {
        guard failed.count < enough, let seed = seeds.next() else { return }
        count += 1
        group.addTask { (seed, try await outcome(of: seed)) }
      }
      for _ in 0..<width { startNext() }
      while let (seed, result) = try await group.next() {
        for (rule, count) in result.exemptions { exemptions[rule, default: 0] += count }
        for (kill, count) in result.kills { kills[kill, default: 0] += count }
        switches += result.switches
        if let failure = result.failure {
          failed.append((seed, result))
          log.write("seed \(seed) \(failure.rule.rawValue): \(failure.detail)")
        }
        startNext()
      }
    }

    let seconds = Date().timeIntervalSince(began)
    log.write(
      "\(count) seeds in \(seconds) s, \(failed.count) failed, exemptions \(exemptions.map { "\($0.key.rawValue) \($0.value)" }.sorted()), kills \(kills.map { "\($0.key) \($0.value)" }.sorted()), switches \(switches)"
    )
    var reported: [Failure] = []
    for (rule, group) in Dictionary(grouping: failed.sorted { $0.seed < $1.seed }, by: { $0.result.failure!.rule }) {
      for (seed, result) in group.prefix(shrinks) {
        let shrunk = try await shrink(scenario(seed), keeping: result.failure!)
        let failure = Failure(
          seed: seed, rule: rule, shrunk: shrunk, report: try await SyncSimulation.run(shrunk).report)
        log.write("\n\(failure.summary)")
        reported.append(failure)
      }
    }
    return reported
  }

  /// With `WHIRR_SIM_TWICE=1` every seed runs twice, and a difference is a failure of its own.
  private static func outcome(of seed: UInt64) async throws -> SimulationResult {
    let scenario = scenario(seed)
    var result = try await SyncSimulation.run(scenario)
    guard environment["WHIRR_SIM_TWICE"] == "1" else { return result }
    let again = try await SyncSimulation.run(scenario)
    if again != result {
      let same = zip(result.trace, again.trace).prefix { $0 == $1 }.count
      let around = max(0, same - 12)
      func excerpt(_ trace: [String]) -> String { trace.dropFirst(around).prefix(20).joined(separator: "\n") }
      result.failure = SimulationFailure(
        rule: .simulatorIsSound,
        detail: "two runs differ after \(same) lines\n\(excerpt(result.trace))\n--- and\n\(excerpt(again.trace))")
    }
    return result
  }

  private static func shrink(
    _ scenario: SimulatedScenario, keeping failure: SimulationFailure
  ) async throws -> SimulatedScenario {
    try await ScenarioShrinker {
      guard let found = try await SyncSimulation.run($0).failure else { return false }
      return found.rule == failure.rule && found.isReading == failure.isReading
    }.shrink(scenario)
  }
}

/// Appends as it goes, so a long hunt can be read while it runs.
private struct HuntLog {
  let path: String?

  func write(_ line: String) {
    guard let path else { return print(line) }
    let url = URL(fileURLWithPath: path)
    if FileManager.default.fileExists(atPath: path) == false { try? Data().write(to: url) }
    guard let file = try? FileHandle(forWritingTo: url) else { return }
    defer { try? file.close() }
    _ = try? file.seekToEnd()
    try? file.write(contentsOf: Data((line + "\n").utf8))
  }
}
