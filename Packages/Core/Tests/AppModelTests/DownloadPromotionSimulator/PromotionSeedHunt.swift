import Foundation
import TestSupport

/// Reduces a failing history to the fewest events that still break the same rule and still reach
/// the overlap it failed in.
enum PromotionScenarioShrinker {
  static func shrink(
    _ scenario: PromotionScenario, stillFails: (PromotionScenario) async throws -> Bool
  ) async throws -> PromotionScenario {
    var best = scenario
    var attemptsLeft = 200
    var size = max(1, best.events.count / 2)
    while attemptsLeft > 0 {
      let before = best
      var start = 0
      while start < best.events.count, attemptsLeft > 0 {
        var candidate = best
        candidate.events.removeSubrange(start..<min(start + size, candidate.events.count))
        attemptsLeft -= 1
        if try await stillFails(candidate) { best = candidate } else { start += size }
      }
      if size > 1 { size /= 2 } else if best == before { break }
    }
    return best
  }
}

/// Runs a range of seeds a few at a time and reports each kind of failure once, shrunk.
///
/// `WHIRR_PROMOTION_SIM_SEEDS` asks for it, as ranges and single seeds such as `1-1000,2040`.
enum PromotionSeedHunt {
  private static let environment = ProcessInfo.processInfo.environment
  static var isRequested: Bool { environment["WHIRR_PROMOTION_SIM_SEEDS"] != nil }

  private static var seeds: [UInt64] {
    (environment["WHIRR_PROMOTION_SIM_SEEDS"] ?? "").split(separator: ",").flatMap { part -> [UInt64] in
      let bounds = part.split(separator: "-").compactMap { UInt64($0) }
      guard let first = bounds.first, let last = bounds.last, first <= last else { return [] }
      return Array(first...last)
    }
  }

  private static let running = Locked<[UInt64: Date]>([:])

  /// A history that nothing resumes would hold the build lock, so the process ends, naming the seed.
  private static func startWatchdog() {
    Thread.detachNewThread {
      while true {
        Thread.sleep(forTimeInterval: 2)
        let stuck = running.value.filter { Date().timeIntervalSince($0.value) > 60 }.keys.sorted()
        guard stuck.isEmpty == false else { continue }
        for seed in stuck { log("seed \(seed) hung\n\(PromotionScenario(seed: seed).source)") }
        exit(1)
      }
    }
  }

  private static func watched(_ seed: UInt64, _ scenario: PromotionScenario) async throws -> PromotionResult {
    running.withValue { $0[seed] = Date() }
    defer { running.withValue { $0[seed] = nil } }
    return try await PromotionSimulation.run(scenario)
  }

  /// Returns what each kind of failure looks like at its smallest.
  static func run() async throws -> [String] {
    startWatchdog()
    let seeds = Self.seeds
    guard seeds.isEmpty == false else { return ["WHIRR_PROMOTION_SIM_SEEDS names no seeds"] }
    let began = Date()
    var failed: [(seed: UInt64, failure: PromotionFailure)] = []
    var shown: Set<PromotionRule> = []
    var counts: [String: Int] = [:]
    var losses: [(seconds: Double, distance: Double)] = []
    try await withThrowingTaskGroup(of: (UInt64, PromotionResult).self) { group in
      var waiting = seeds.makeIterator()
      func startNext() {
        guard let seed = waiting.next() else { return }
        group.addTask { (seed, try await outcome(of: seed)) }
      }
      // One fewer than the on-disk scope cap, so the hunt never starves another suite.
      for _ in 0..<3 { startNext() }
      while let (seed, result) = try await group.next() {
        counts.merge(result.counts, uniquingKeysWith: +)
        losses += result.losses
        if let failure = result.failure {
          failed.append((seed, failure))
          // The first of each kind in full, since one that hangs on timing may not fail again.
          let isFirst = shown.insert(failure.rule).inserted
          log("seed \(seed) \(isFirst ? result.report : "\(failure.rule.rawValue): \(failure.detail)")")
        }
        startNext()
      }
    }
    let list = counts.sorted { $0.key < $1.key }.map { "  \($0.key): \($0.value)" }.joined(separator: "\n")
    log("\(seeds.count) seeds in \(Int(Date().timeIntervalSince(began))) s, \(failed.count) failed\n\(list)")
    log("lost listening: \(spread(losses.map(\.seconds)))\nolder places: \(spread(losses.map(\.distance)))")
    return try await smallest(failed)
  }

  private static func spread(_ values: [Double]) -> String {
    let sorted = values.filter { $0 > 0.5 }.sorted()
    guard let worst = sorted.last else { return "none" }
    return "\(sorted.count) times, typically \(sorted[sorted.count / 2]) s, at worst \(worst) s"
  }

  private static func smallest(_ failed: [(seed: UInt64, failure: PromotionFailure)]) async throws -> [String] {
    var reports: [String] = []
    for (rule, group) in Dictionary(grouping: failed.sorted { $0.seed < $1.seed }, by: \.failure.rule) {
      guard let seed = group.first?.seed else { continue }
      let scenario = PromotionScenario(seed: seed)
      let overlaps = overlaps(in: try await watched(seed, scenario))
      let shrunk = try await PromotionScenarioShrinker.shrink(scenario) {
        let result = try await watched(seed, $0)
        return result.failure?.rule == rule && (overlaps.isEmpty || Self.overlaps(in: result).isEmpty == false)
      }
      let report = "seed \(seed) \(try await watched(seed, shrunk).report)\n\(shrunk.source)"
      log("\n\(report)")
      reports.append(report)
    }
    return reports
  }

  private static func overlaps(in result: PromotionResult) -> Set<String> {
    Set(result.counts.keys.filter { $0.contains("while held") })
  }

  /// With `WHIRR_PROMOTION_SIM_TWICE=1` every seed runs twice, and a difference is a failure.
  private static func outcome(of seed: UInt64) async throws -> PromotionResult {
    let scenario = PromotionScenario(seed: seed)
    var result = try await watched(seed, scenario)
    guard environment["WHIRR_PROMOTION_SIM_TWICE"] == "1" else { return result }
    let again = try await watched(seed, scenario)
    if again.ranTheSame(as: result) == false {
      let same = zip(result.trace, again.trace).prefix { $0 == $1 }.count
      result.failure = PromotionFailure(
        rule: .simulatorIsSound,
        detail: "two runs differ after \(same) lines\n\(result.difference(after: same))\n"
          + again.difference(after: same))
    }
    return result
  }

  /// Appends as it goes, so a long hunt can be read while it runs.
  private static func log(_ line: String) {
    guard let path = environment["WHIRR_PROMOTION_SIM_LOG"] else { return print(line) }
    if FileManager.default.fileExists(atPath: path) == false { try? Data().write(to: URL(fileURLWithPath: path)) }
    guard let file = FileHandle(forWritingAtPath: path) else { return }
    defer { try? file.close() }
    _ = try? file.seekToEnd()
    try? file.write(contentsOf: Data((line + "\n").utf8))
  }
}
