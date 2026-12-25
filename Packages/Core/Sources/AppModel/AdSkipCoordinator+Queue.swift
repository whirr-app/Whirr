import AdSkip
import Foundation
import Persistence

/// Audio-gated scheduling: every episode is decoded once for its silences and audio print, its
/// print is matched against the others' and the store's, and only the stretches whose audio recurs
/// (stage 1) and the look-backs before what was kept (stage 2) are transcribed.
///
/// An episode's row is `.decoded` until its first planned windows are covered, then `.analysed`,
/// and stays so if a later arrival grows its windows while the new stretch waits.
extension AdSkipCoordinator {
  /// One unit of the worker's queue.
  enum Work {
    case decode(AdSkipLocalEpisode, AdSkipEpisodeRecord?)
    case transcribe(AdSkipLocalEpisode, AdSkipEpisodeRecord, windows: [TimeSpan])

    var episode: AdSkipLocalEpisode {
      switch self {
      case .decode(let episode, _), .transcribe(let episode, _, _): episode
      }
    }

    var isTranscription: Bool {
      if case .transcribe = self { return true }
      return false
    }
  }

  enum WorkOutcome: Sendable {
    case decoded(DecodedAudio)
    case transcribed(Transcript)
  }

  // MARK: - Queue

  /// The next unit of work: the prioritized episode's decode or missing windows first, then every
  /// outstanding decode, then the oldest row's missing windows.
  /// `priorityOnly` is Check Now's queue: the prioritized episode's work and nothing after it, so
  /// the backlog never drains on battery.
  func nextWork(stored: [AdSkipEpisodeRecord], priorityOnly: Bool = false) async throws -> Work? {
    let work = try await queuedWork(stored: stored, priorityOnly: priorityOnly)
    // A priority-only read says nothing about the backlog, which may still wait.
    if priorityOnly == false {
      hasQueuedWork = work != nil
    } else if work != nil {
      hasQueuedWork = true
    }
    return work
  }

  private func queuedWork(stored: [AdSkipEpisodeRecord], priorityOnly: Bool) async throws -> Work? {
    guard let localEpisodes else { return nil }
    let rows = Self.byIdentity(stored)
    if let priority, let episode = localEpisodes[priority], isSchedulable(episode) == false {
      // An unreadable file has nothing the queue would run.
      retireGrantIfSpent(rows[priority])
    } else if let priority, let episode = localEpisodes[priority] {
      if needsDecode(episode, stored: rows[priority]) { return .decode(episode, rows[priority]) }
      if let row = rows[priority] {
        let windows = try await missingWindows(of: row)
        if !windows.isEmpty, !refreshBackedOff(row) {
          return .transcribe(episode, row, windows: windows)
        }
        retireGrantIfSpent(row)
      }
    }
    guard priorityOnly == false else { return nil }
    let decode = localEpisodes.values
      .filter { isSchedulable($0) && needsDecode($0, stored: rows[$0.identity]) }
      .min { $0.identity.episodeKey < $1.identity.episodeKey }
    if let decode { return .decode(decode, rows[decode.identity]) }
    // `stored` is in row id order, so the oldest row's gap goes first.
    for row in stored {
      guard let episode = localEpisodes[row.identity], isSchedulable(episode), !refreshBackedOff(row)
      else { continue }
      let windows = try await missingWindows(of: row)
      if windows.isEmpty == false { return .transcribe(episode, row, windows: windows) }
    }
    return nil
  }

  /// `nextWork`, measured as a `replan` when a measurement is attached.
  func measuredNextWork(stored: [AdSkipEpisodeRecord], priorityOnly: Bool = false) async throws -> Work? {
    guard let measurement = dependencies.matchingMeasurement else {
      return try await nextWork(stored: stored, priorityOnly: priorityOnly)
    }
    let (queries, pairChecks) = (plans.stageOneQueries, plans.stageOnePairChecks)
    await measurement.willStart(.replan)
    do {
      let work = try await nextWork(stored: stored, priorityOnly: priorityOnly)
      await measurement.didFinish(
        .replan,
        AdSkipMatchingDetail(
          queries: plans.stageOneQueries - queries, librarySize: plans.audioLibrary?.references.count,
          pairChecks: plans.stageOnePairChecks - pairChecks))
      return work
    } catch {
      await measurement.didFinish(
        .replan,
        AdSkipMatchingDetail(
          queries: plans.stageOneQueries - queries, pairChecks: plans.stageOnePairChecks - pairChecks,
          succeeded: false))
      throw error
    }
  }

  func isSchedulable(_ episode: AdSkipLocalEpisode) -> Bool {
    Self.isAnalysable(episode) && unreadableFiles.contains(episode.identity) == false
  }

  /// Whether the episode still needs its one decode: no row, failed under an older transcriber or
  /// due a retry, or transcribed in full before audio prints existed.
  func needsDecode(_ episode: AdSkipLocalEpisode, stored row: AdSkipEpisodeRecord?) -> Bool {
    guard isSchedulable(episode) else { return false }
    guard let row else { return true }
    switch row.state {
    case .failed:
      guard row.transcriberRevision == dependencies.transcriberRevision else { return true }
      guard let due = retryDate(of: row) else { return false }
      return dependencies.now() >= due
    case .decoded, .analysed: return row.audioPrintFileName == nil
    }
  }

  /// Ends Check Now once its episode is analysed and owes nothing: no window the queue would run
  /// (its caller checks) and no recompute that can ask for more. A recompute owed only to other
  /// downloads' decodes changes nothing of this episode, and waits for the charger.
  func retireGrantIfSpent(_ row: AdSkipEpisodeRecord?) {
    guard let row, row.identity == grantedPriority, row.state == .analysed,
      isRecomputePending == false || isRecomputeOwedOnlyToDecodes
    else { return }
    grantedPriority = nil
  }

  /// When a failed row may be tried again under the current transcriber; nil once it has given up.
  /// Nothing wakes the worker when the back-off passes: the next activation, power change,
  /// download or overnight run does, which is soon enough for an hour's wait.
  func retryDate(of row: AdSkipEpisodeRecord) -> Date? {
    FailureRetry.retryDate(failures: row.failureCount, failedAt: row.analysedAt)
  }

  /// A failed row waiting out its back-off: it will be tried again, so it has not failed for good.
  func isAwaitingRetry(_ row: AdSkipEpisodeRecord) -> Bool {
    guard row.state == .failed, row.transcriberRevision == dependencies.transcriberRevision,
      let due = retryDate(of: row)
    else { return false }
    return dependencies.now() < due
  }

  /// The failures already recorded under the current transcriber, which the next one adds to.
  func priorFailures(_ row: AdSkipEpisodeRecord?) -> Int {
    guard let row, row.transcriberRevision == dependencies.transcriberRevision else { return 0 }
    return row.failureCount
  }

  /// A failed refresh keeps its analysed row and usable transcript. It waits out the same back-off
  /// as a first analysis, without decoding the episode again; once that gives up, it is tried
  /// weekly rather than never, since its windows can change with every ad learned meanwhile.
  func refreshBackedOff(_ row: AdSkipEpisodeRecord) -> Bool {
    guard row.state == .analysed, priorFailures(row) > 0 else { return false }
    let due =
      retryDate(of: row) ?? row.analysedAt.addingTimeInterval(FailureRetry.givenUpRefreshInterval)
    return dependencies.now() < due
  }

  /// The wanted seconds the row's transcript does not cover yet. On an analysed row it also keeps
  /// `refreshPending` true to what it finds: a new gap is stored, so the player can offer Check Now
  /// after a relaunch, and a stored flag with no gap left owes the recompute that clears it and
  /// publishes the ranges of the plan that no longer asks.
  func missingWindows(of row: AdSkipEpisodeRecord) async throws -> [TimeSpan] {
    let missing = try await outstandingWindows(of: row)
    guard row.state == .analysed, let id = row.id else { return missing }
    if missing.isEmpty == false, row.refreshPending == false {
      try await dependencies.episodes.setRefreshPending(true, forEpisodeId: id)
      statusChanges.signal()
    } else if missing.isEmpty, row.refreshPending {
      isRecomputePending = true
    }
    return missing
  }

  /// `missingWindows` without its bookkeeping, for the recompute that sets the flag itself.
  func outstandingWindows(of row: AdSkipEpisodeRecord) async throws -> [TimeSpan] {
    guard row.state != .failed, row.audioPrintFileName != nil, let name = row.transcriptFileName
    else { return [] }
    guard let coverage = plans.transcriptCoverage(fileName: name) else {
      // The recompute finds the transcript unreadable and has the episode decoded again.
      isRecomputePending = true
      return []
    }
    let wanted = try await wantedWindows(of: row, coverage: coverage)
    return TranscriptionWindows.missing(wanted, covered: coverage.spans)
  }

  /// Stage 1, whatever stage 2 the last recompute asked for, and the post-roll tail when its
  /// trigger fires, inside the file; the whole file under the debug switch's whole-file mode. The
  /// tail is covered-only, as stage 2 is: it never joins the index view, nor the first windows that
  /// make a row `.analysed`.
  func wantedWindows(
    of row: AdSkipEpisodeRecord, coverage: TranscriptCoverage
  ) async throws -> [TimeSpan] {
    let duration = coverage.duration
    guard let plan = try await stageOnePlan(of: row) else {
      return [TimeSpan(start: 0, end: duration)]
    }
    let tail = TranscriptionWindows.tailSilence(
      silences: coverage.silences, duration: duration, sameShow: plan.sameShowEdges
    ).map { TranscriptionWindows.tailWindow(after: $0, duration: duration) }
    return TranscriptionWindows.clamped(
      plan.windows + (plans.stageTwoWindows[row.identity] ?? []) + (tail.map { [$0] } ?? []),
      duration: duration)
  }
}
