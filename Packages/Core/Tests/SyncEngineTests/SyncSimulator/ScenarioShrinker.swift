import Foundation

/// Reduces a failing scenario to the fewest, smallest events that still break the same rule.
///
/// Events are safe in any state, so any subset is a valid history. The result is minimal in one
/// sense only: removing any single event, or making any single number smaller, makes it pass.
struct ScenarioShrinker {
  /// Runs a scenario and says whether it still fails the way the original did.
  let stillFails: (SimulatedScenario) async throws -> Bool
  /// A stop for a scenario that shrinks slowly. Each attempt is a whole run.
  var maximumAttempts = 600

  func shrink(_ scenario: SimulatedScenario) async throws -> SimulatedScenario {
    var search = Search(best: scenario, attemptsLeft: maximumAttempts)
    var before: SimulatedScenario
    repeat {
      before = search.best
      try await removeEvents(&search)
      try await simplifyDevices(&search)
      try await useOneBook(&search)
      try await reduceAmounts(&search)
    } while search.best != before && search.attemptsLeft > 0
    return search.best
  }

  private struct Search {
    var best: SimulatedScenario
    var attemptsLeft: Int
  }

  /// Keeps `candidate` if it still fails.
  private func attempt(_ candidate: SimulatedScenario, _ search: inout Search) async throws -> Bool {
    guard candidate != search.best, search.attemptsLeft > 0 else { return false }
    search.attemptsLeft -= 1
    guard try await stillFails(candidate) else { return false }
    search.best = candidate
    return true
  }

  /// Halves first, then quarters, down to single events.
  private func removeEvents(_ search: inout Search) async throws {
    var size = max(1, search.best.events.count / 2)
    while true {
      var start = 0
      while start < search.best.events.count {
        var candidate = search.best
        candidate.events.removeSubrange(start..<min(start + size, candidate.events.count))
        if try await attempt(candidate, &search) == false { start += size }
      }
      if size == 1 { return }
      size /= 2
    }
  }

  private func simplifyDevices(_ search: inout Search) async throws {
    while search.best.downloaded.count > 1 {
      var candidate = search.best
      candidate.downloaded.removeLast()
      candidate.events.removeAll { ($0.device ?? 0) >= candidate.downloaded.count }
      if try await attempt(candidate, &search) == false { break }
    }
    for index in search.best.downloaded.indices where search.best.downloaded[index] {
      var candidate = search.best
      candidate.downloaded[index] = false
      _ = try await attempt(candidate, &search)
    }
  }

  /// A failure that needs only one book is easier to read with one.
  private func useOneBook(_ search: inout Search) async throws {
    var candidate = search.best
    candidate.events = candidate.events.compactMap(\.onFirstBook)
    _ = try await attempt(candidate, &search)
  }

  /// Bisects each number towards zero.
  private func reduceAmounts(_ search: inout Search) async throws {
    for index in search.best.events.indices {
      guard let amount = search.best.events[index].amount else { continue }
      var passes = -1
      var fails = amount
      while fails - passes > 1 {
        let middle = passes == -1 ? 0 : (passes + fails) / 2
        var candidate = search.best
        candidate.events[index] = candidate.events[index].withAmount(middle)
        if try await attempt(candidate, &search) { fails = middle } else { passes = middle }
      }
    }
  }
}
