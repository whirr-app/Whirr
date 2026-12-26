import Foundation

/// Runs a range of seeds and reports each kind of failure once, shrunk.
///
///     WHIRR_PLAYER_SIM_SEEDS=1-1000 swift test --package-path Packages/Core --filter PlayerSeedHuntTests
///
/// `_STAGE` (1 to 4) limits the events, `_LOG` appends the report to a file, `_SHRINKS` sets how many
/// failures of each rule are shrunk, and `_TWICE=1` runs every seed twice and compares.
@MainActor
enum PlayerSeedHunt {
  private static let environment = ProcessInfo.processInfo.environment
  nonisolated static var isRequested: Bool {
    ProcessInfo.processInfo.environment["WHIRR_PLAYER_SIM_SEEDS"] != nil
  }

  private static func setting(_ name: String) -> String? { environment["WHIRR_PLAYER_SIM_" + name] }

  static func run() async -> Int {
    let stage = PlayerSimulationStage(rawValue: Int(setting("STAGE") ?? "") ?? 4) ?? .podcasts
    let began = Date()
    var failures: [(seed: UInt64, failure: PlayerFailure)] = []
    var count = 0
    for seed in seeds {
      count += 1
      let scenario = PlayerScenario(seed: seed, stage: stage)
      let twice = setting("TWICE") == "1"
      let result = await PlayerSimulation.run(scenario, keepsTrace: twice)
      if twice, await PlayerSimulation.run(scenario) != result {
        failures.append((seed, .init(rule: .simulatorIsSound, detail: "two runs differ")))
      } else if let failure = result.failure {
        failures.append((seed, failure))
      }
    }
    log("\(count) seeds in \(Date().timeIntervalSince(began)) s, \(failures.count) failed")
    for (seed, failure) in failures { log("seed \(seed) \(failure.rule.rawValue): \(failure.detail)") }
    let shrinks = Int(setting("SHRINKS") ?? "") ?? 2
    for (rule, group) in Dictionary(grouping: failures, by: \.failure.rule).sorted(by: {
      $0.key.rawValue < $1.key.rawValue
    })
    where rule != .simulatorIsSound {
      for (seed, _) in group.prefix(shrinks) {
        let shrunk = await PlayerScenarioShrinker(rule: rule).shrink(PlayerScenario(seed: seed, stage: stage))
        log("\nseed \(seed) \(shrunk.source)\n\(await PlayerSimulation.run(shrunk).report)")
      }
    }
    return failures.count
  }

  /// Ranges and single seeds, such as `1-1000` or `6,27,51`.
  private static var seeds: [UInt64] {
    (setting("SEEDS") ?? "").split(separator: ",").flatMap { part -> [UInt64] in
      let bounds = part.split(separator: "-").compactMap { UInt64($0) }
      guard let first = bounds.first, let last = bounds.last, first <= last else { return [] }
      return Array(first...last)
    }
  }

  private static func log(_ line: String) {
    guard let path = setting("LOG") else { return print(line) }
    let url = URL(fileURLWithPath: path)
    if FileManager.default.fileExists(atPath: path) == false { try? Data().write(to: url) }
    guard let file = try? FileHandle(forWritingTo: url) else { return }
    defer { try? file.close() }
    _ = try? file.seekToEnd()
    try? file.write(contentsOf: Data((line + "\n").utf8))
  }
}
