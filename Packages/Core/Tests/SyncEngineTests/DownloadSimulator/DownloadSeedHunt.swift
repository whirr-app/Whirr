import Foundation
import TestSupport

/// Reduces a failing history to the fewest events that still break the same rule.
enum DownloadScenarioShrinker {
  static func shrink(
    _ scenario: DownloadScenario, stillFails: (DownloadScenario) async throws -> Bool
  ) async throws -> DownloadScenario {
    var best = scenario
    // Each attempt is a whole run.
    var attemptsLeft = 400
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

/// Runs a range of seeds, a few at a time, and reports each kind of failure once, shrunk.
///
/// `WHIRR_DOWNLOAD_SIM_SEEDS` asks for it, as ranges and single seeds such as `1-1000,2040`.
enum DownloadSeedHunt {
  private static let environment = ProcessInfo.processInfo.environment
  static var isRequested: Bool { environment["WHIRR_DOWNLOAD_SIM_SEEDS"] != nil }

  private static var seeds: [UInt64] {
    (environment["WHIRR_DOWNLOAD_SIM_SEEDS"] ?? "").split(separator: ",").flatMap { part -> [UInt64] in
      let bounds = part.split(separator: "-").compactMap { UInt64($0) }
      guard let first = bounds.first, let last = bounds.last, first <= last else { return [] }
      return Array(first...last)
    }
  }

  private static let running = Locked<[UInt64: Date]>([:])

  /// A seed takes well under a second. One that waits for ever would hold the build lock, and a task
  /// that nothing resumes cannot be cancelled, so the whole process ends, naming the seed.
  private static func startWatchdog() {
    let limit = Double(environment["WHIRR_DOWNLOAD_SIM_SEED_LIMIT"] ?? "") ?? 60
    Thread.detachNewThread {
      while true {
        Thread.sleep(forTimeInterval: 2)
        let stuck = running.value.filter { Date().timeIntervalSince($0.value) > limit }.keys.sorted()
        guard stuck.isEmpty == false else { continue }
        log("hung after \(Int(limit)) s: seeds \(stuck)")
        for seed in stuck { log(DownloadScenario(seed: seed).source) }
        exit(1)
      }
    }
  }

  private static func watched(_ seed: UInt64, _ scenario: DownloadScenario) async throws -> DownloadSimulationResult {
    running.withValue { $0[seed] = Date() }
    defer { running.withValue { $0[seed] = nil } }
    return try await DownloadSimulation.run(scenario)
  }

  /// Returns what each kind of failure looks like at its smallest.
  static func run() async throws -> [String] {
    startWatchdog()
    var seeds = Self.seeds.makeIterator()
    let began = Date()
    var failed: [(seed: UInt64, failure: DownloadFailure)] = []
    var exemptions: [String: Int] = [:]
    var counts: [String: Int] = [:]
    var ran = 0
    // One fewer than the on-disk scope cap, so the hunt never starves another suite.
    let width = Int(environment["WHIRR_DOWNLOAD_SIM_WIDTH"] ?? "") ?? 3
    let enough = Int(environment["WHIRR_DOWNLOAD_SIM_STOP_AFTER"] ?? "") ?? .max
    try await withThrowingTaskGroup(of: (UInt64, DownloadSimulationResult).self) { group in
      func startNext() {
        guard failed.count < enough, let seed = seeds.next() else { return }
        ran += 1
        group.addTask { (seed, try await outcome(of: seed)) }
      }
      for _ in 0..<width { startNext() }
      while let (seed, result) = try await group.next() {
        exemptions.merge(result.exemptions, uniquingKeysWith: +)
        counts.merge(result.counts, uniquingKeysWith: +)
        if let failure = result.failure {
          failed.append((seed, failure))
          log("seed \(seed) \(failure.rule.rawValue): \(failure.detail)")
        }
        startNext()
      }
    }
    let seconds = Int(Date().timeIntervalSince(began))
    log("\(ran) seeds in \(seconds) s, \(failed.count) failed, exemptions \(list(exemptions)), counts \(list(counts))")
    return try await smallest(failed)
  }

  private static func list(_ counts: [String: Int]) -> String {
    counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
  }

  private static func smallest(_ failed: [(seed: UInt64, failure: DownloadFailure)]) async throws -> [String] {
    let shrinks = Int(environment["WHIRR_DOWNLOAD_SIM_SHRINKS"] ?? "") ?? 1
    var reports: [String] = []
    for (rule, group) in Dictionary(grouping: failed.sorted { $0.seed < $1.seed }, by: \.failure.rule) {
      for (seed, _) in group.prefix(shrinks) {
        let shrunk = try await DownloadScenarioShrinker.shrink(DownloadScenario(seed: seed)) {
          try await watched(seed, $0).failure?.rule == rule
        }
        let report = "seed \(seed) \(try await watched(seed, shrunk).report)\n\(shrunk.source)"
        log("\n\(report)")
        reports.append(report)
      }
    }
    return reports
  }

  /// With `WHIRR_DOWNLOAD_SIM_TWICE=1` every seed runs twice, and a difference is a failure of its own.
  private static func outcome(of seed: UInt64) async throws -> DownloadSimulationResult {
    let scenario = DownloadScenario(seed: seed)
    var result = try await watched(seed, scenario)
    guard environment["WHIRR_DOWNLOAD_SIM_TWICE"] == "1" else { return result }
    let again = try await watched(seed, scenario)
    guard again != result else { return result }
    let same = zip(result.trace, again.trace).prefix { $0 == $1 }.count
    func excerpt(_ trace: [String]) -> String {
      trace.dropFirst(max(0, same - 12)).prefix(20).joined(separator: "\n")
    }
    result.failure = DownloadFailure(
      rule: .simulatorIsSound,
      detail: "two runs differ after \(same) lines\n\(excerpt(result.trace))\n--- and\n\(excerpt(again.trace))")
    return result
  }

  /// Appends as it goes, so a long hunt can be read while it runs.
  private static func log(_ line: String) {
    guard let path = environment["WHIRR_DOWNLOAD_SIM_LOG"] else { return print(line) }
    if FileManager.default.fileExists(atPath: path) == false { try? Data().write(to: URL(fileURLWithPath: path)) }
    guard let file = FileHandle(forWritingAtPath: path) else { return }
    defer { try? file.close() }
    _ = try? file.seekToEnd()
    try? file.write(contentsOf: Data((line + "\n").utf8))
  }
}
