import Foundation

/// Runs many random histories, and shortens the first few that break a rule.
struct PodcastCloudSeedHunt: Sendable {
  struct Finding: Sendable {
    let seed: UInt64
    let failure: String
    let shortest: String?
  }

  struct Report: Sendable {
    var failures: [Finding] = []
    var counts: [String: Int] = [:]
    var seconds = 0.0

    var summary: String {
      let found = failures.map { "seed \($0.seed): \($0.failure)\n\($0.shortest ?? "")" }
      let counted = counts.sorted { $0.key < $1.key }.map { "\($0.value) × \($0.key)" }
      return (["\(failures.count) failed in \(Int(seconds)) s"] + counted + found).joined(separator: "\n")
    }
  }

  private struct Outcome: Sendable {
    let seed: UInt64
    let failure: PodcastCloudSimulationFailure?
    let other: String?
    let counts: [String: Int]
  }

  let seeds: ClosedRange<UInt64>
  var shrinks = 3
  var log: String?
  private static let width = 4

  static func fromEnvironment() -> PodcastCloudSeedHunt? {
    let environment = ProcessInfo.processInfo.environment
    guard let range = environment["WHIRR_PODCAST_SIM_SEEDS"] else { return nil }
    let ends = range.split(separator: "-").compactMap { UInt64($0) }
    guard let first = ends.first, let last = ends.last, first <= last else { return nil }
    return PodcastCloudSeedHunt(
      seeds: first...last, shrinks: environment["WHIRR_PODCAST_SIM_SHRINKS"].flatMap(Int.init) ?? 3,
      log: environment["WHIRR_PODCAST_SIM_LOG"])
  }

  func run() async -> Report {
    let started = Date()
    var report = Report()
    await withTaskGroup(of: Outcome.self) { group in
      var waiting = seeds.makeIterator()
      for _ in 0..<Self.width {
        if let seed = waiting.next() { group.addTask { await Self.outcome(seed) } }
      }
      for await outcome in group {
        report.counts.merge(outcome.counts, uniquingKeysWith: +)
        if let failure = outcome.failure?.description ?? outcome.other {
          report.failures.append(Finding(seed: outcome.seed, failure: failure, shortest: nil))
        }
        if let seed = waiting.next() { group.addTask { await Self.outcome(seed) } }
      }
    }
    report.failures.sort { $0.seed < $1.seed }
    for index in report.failures.indices.prefix(shrinks) {
      let found = report.failures[index]
      report.failures[index] = Finding(
        seed: found.seed, failure: found.failure, shortest: await Self.shortest(seed: found.seed))
    }
    report.seconds = Date().timeIntervalSince(started)
    if let log { try? (report.summary + "\n").write(toFile: log, atomically: true, encoding: .utf8) }
    return report
  }

  private static func outcome(_ seed: UInt64) async -> Outcome {
    let simulation = PodcastCloudSimulation(PodcastCloudSimulatedHistory(seed: seed))
    do {
      try await simulation.run()
      return Outcome(seed: seed, failure: nil, other: nil, counts: simulation.counts)
    } catch let failure as PodcastCloudSimulationFailure {
      return Outcome(seed: seed, failure: failure, other: nil, counts: simulation.counts)
    } catch {
      return Outcome(seed: seed, failure: nil, other: "\(error)", counts: simulation.counts)
    }
  }

  /// The same rule still broken with as few events as removing them one run at a time finds.
  private static func shortest(seed: UInt64) async -> String {
    var history = PodcastCloudSimulatedHistory(seed: seed)
    guard let rule = await outcome(of: history).0 else { return "did not fail again" }
    var size = history.events.count / 2
    while size > 0 {
      var start = 0
      while start < history.events.count {
        var shorter = history
        shorter.events.removeSubrange(start..<min(start + size, history.events.count))
        if await outcome(of: shorter).0 == rule { history = shorter } else { start += size }
      }
      size /= 2
    }
    let (_, text) = await outcome(of: history)
    return history.source + "\n" + text
  }

  private static func outcome(
    of history: PodcastCloudSimulatedHistory
  ) async -> (PodcastCloudSimulationFailure.Rule?, String) {
    let simulation = PodcastCloudSimulation(history)
    do {
      try await simulation.run()
      return (nil, "")
    } catch {
      let failure = error as? PodcastCloudSimulationFailure
      return (failure?.rule, "\(error)\n" + simulation.trace.joined(separator: "\n"))
    }
  }
}
