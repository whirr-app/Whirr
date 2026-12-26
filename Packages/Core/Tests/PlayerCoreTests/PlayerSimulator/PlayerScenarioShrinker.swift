/// Reduces a failing history to the fewest, smallest events and plainest settings that still break
/// the same rule, as the sync simulator's shrinker does.
@MainActor
struct PlayerScenarioShrinker {
  let rule: PlayerRule
  var maximumAttempts = 1500

  func shrink(_ scenario: PlayerScenario) async -> PlayerScenario {
    var best = scenario
    var attemptsLeft = maximumAttempts
    func attempt(_ candidate: PlayerScenario) async -> Bool {
      guard candidate != best, attemptsLeft > 0 else { return false }
      attemptsLeft -= 1
      guard await PlayerSimulation.run(candidate, keepsTrace: false).failure?.rule == rule else { return false }
      best = candidate
      return true
    }
    var before: PlayerScenario
    repeat {
      before = best
      // Halves first, then quarters, down to single events.
      var size = max(1, best.events.count / 2)
      while size >= 1 {
        var start = 0
        while start < best.events.count {
          var candidate = best
          candidate.events.removeSubrange(start..<min(start + size, candidate.events.count))
          if await attempt(candidate) == false { start += size }
        }
        size = size == 1 ? 0 : size / 2
      }
      for simplify in Self.plainerSettings {
        var candidate = best
        simplify(&candidate)
        _ = await attempt(candidate)
      }
      for index in best.events.indices {
        guard let amount = best.events[index].amount else { continue }
        var (passes, fails) = (-1, amount)
        while fails - passes > 1 {
          let middle = passes == -1 ? 0 : (passes + fails) / 2
          var candidate = best
          candidate.events[index] = candidate.events[index].withAmount(middle)
          if await attempt(candidate) { fails = middle } else { passes = middle }
        }
      }
    } while best != before && attemptsLeft > 0
    return best
  }

  private static let plainerSettings: [(inout PlayerScenario) -> Void] = [
    { $0.isStreamed = false }, { $0.advances = false }, { $0.smartRewind = false },
    { $0.restartsSleepTimer = false }, { $0.ads = .never }, { $0.trim = .never }, { $0.isTrimPrepared = true },
    { $0.intro = 0 }, { $0.outro = 0 },
    { if $0.ads != .never { $0.ads = .withLoad } }, { if $0.trim != .never { $0.trim = .withLoad } },
  ]
}
