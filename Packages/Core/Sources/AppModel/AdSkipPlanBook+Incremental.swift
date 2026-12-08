import AdSkip
import Foundation
import Persistence

/// Incremental audio replanning: the plans a new library keeps because its episode's audio recurs
/// in none of the added prints.
extension AdSkipPlanBook {
  /// The retained plans `library` keeps: every one whose episode's audio recurs in none of the
  /// added prints (a pairwise check). Empty, so every episode is queried, when no plans were
  /// retained or a reference was removed, re-keyed or reordered.
  func plansCarried(
    into library: AudioLibrary, on coordinator: isolated AdSkipCoordinator
  ) async -> [AdSkipEpisodeIdentity: StageOnePlan] {
    guard let retained = retainedPlans else { return [:] }
    let kept = Set(retained.entries)
    guard library.entries.filter(kept.contains) == retained.entries else { return [:] }
    let added = library.entries.indices.filter { kept.contains(library.entries[$0]) == false }
    let candidates = retained.plans.compactMap { identity, plan -> (AdSkipEpisodeIdentity, Int, StageOnePlan)? in
      guard let index = library.queryIndex[identity],
        retained.entryByEpisode[identity] == library.entries[index]
      else { return nil }
      return (identity, index, plan)
    }
    let references = library.references
    let (carried, checks) = await Task.detached(priority: .utility) {
      var checks = 0
      var carried: [AdSkipEpisodeIdentity: StageOnePlan] = [:]
      for (identity, index, plan) in candidates {
        // The kept episode against each added print alone: does its audio recur there?
        let recurs = added.contains { print in
          checks += 1
          return AudioRecurrence.runs(of: 0, in: [references[index], references[print]]).isEmpty == false
        }
        if recurs == false { carried[identity] = plan }
      }
      return (carried, checks)
    }.value
    stageOnePairChecks += checks
    return carried
  }

  // MARK: - Seeding

  /// Whether an arrival should first take the stored plans of the library it changes: no earlier
  /// invalidation kept plans for the next library, so whatever is not planned yet would otherwise be
  /// queried. A cold process is the case that matters: it has planned nothing.
  var seedsBeforeArrival: Bool {
    dependencies.replansIncrementally && dependencies.transcribesWholeFiles == false
      && retainedPlans == nil
  }

  /// Takes each episode's plan stored under `library`'s key that is not planned yet, so the
  /// arrival's invalidation keeps it for the next library. Never queries: an episode with no
  /// stored plan is queried when next planned, as before. A stored plan is what `stageOnePlan`
  /// would read for this library anyway, so taking it early changes no plan.
  func seedStoredPlans(
    in library: AudioLibrary, on coordinator: isolated AdSkipCoordinator
  ) async {
    guard let rows = try? await dependencies.episodes.allEpisodes() else { return }
    for row in rows
    where library.queryIndex[row.identity] != nil && stageOnePlans[row.identity] == nil
      && carriedStageOnePlans[row.identity] == nil
    {
      if let plan = await storedPlan(of: row, in: library, on: coordinator) { adopt(plan, for: row.identity) }
    }
  }
}
