import AdSkip
import Foundation
import Persistence

/// What a listener grant reports while it runs: per-episode fractions, never words.
public struct ListenerGrantProgress: Sendable, Equatable {
  /// The episodes the grant covers so far.
  public var episodes: Int
  /// The sum of their covered fractions, `0...episodes`. Never goes backwards: a finished or
  /// dropped episode counts as one.
  public var completedFraction: Double
  /// Low Power Mode or serious heat is holding the session.
  public var isHeld: Bool

  public init(episodes: Int, completedFraction: Double, isHeld: Bool) {
    self.episodes = episodes
    self.completedFraction = completedFraction
    self.isHeld = isHeld
  }
}

/// How a listener grant ended: counts only.
public struct ListenerGrantReport: Sendable, Equatable {
  public enum Ending: Sendable, Equatable {
    /// Every episode it covered is transcribed.
    case finished
    /// Nothing is left to do, but at least one episode failed or was withdrawn.
    case dropped
    /// The listener's session would not start or run in the background: try again in the
    /// foreground.
    case refused
    /// The speech asset is missing.
    case deferred
    /// Nothing was transcribed for `grantIdleLimit`: held, yielded or unable to start.
    case stalled
    /// The caller cancelled it: the task expired or the listener cancelled it.
    case stopped
  }

  public var ending: Ending
  public var completed: Int
  public var dropped: Int

  public init(ending: Ending, completed: Int = 0, dropped: Int = 0) {
    self.ending = ending
    self.completed = completed
    self.dropped = dropped
  }
}

/// One listener grant's state while it lasts.
struct ListenerGrant {
  /// The episodes it covers, in the order they were asked for.
  var covered: [AdSkipEpisodeIdentity]
  /// The highest covered fraction seen for each, so progress never goes backwards.
  var best: [AdSkipEpisodeIdentity: Double] = [:]
  let onProgress: @Sendable (ListenerGrantProgress) -> Void
  let continuation: CheckedContinuation<ListenerGrantReport, Never>
  var ending: ListenerGrantReport.Ending?
  var lastProgress: ListenerGrantProgress?
  /// Ends the grant after `grantIdleLimit` without progress; replaced on every change.
  var idleTimer: Task<Void, Never>?
  var idleGeneration = 0
  /// Its first request may have reached the coordinator before the first sweep, when an episode
  /// can be ignored as not yet local: asked again once the sweep is done.
  var isRequestOwed = true

  /// The first reason to stop wins.
  mutating func end(_ ending: ListenerGrantReport.Ending) {
    if self.ending == nil { self.ending = ending }
  }
}

/// A grant the listener's own action holds, typically a continued-processing task started by a
/// tap on Transcribe: the listener's requests start and run with the app in the background until
/// they are done.
extension EpisodeTranscriptCoordinator {
  /// Whether a session may start or keep running with the app in the background.
  var hasBackgroundGrant: Bool { overnight != nil || listenerGrant != nil }

  /// Asks for `identity`'s transcript and lets the listener's requests run with the app in the
  /// background until every one it covers is done or withdrawn, a background refusal or deferral
  /// ends it, nothing is transcribed for `grantIdleLimit`, or the caller's task is cancelled. A
  /// request made while it lasts joins it. A cancelled grant returns only after a background
  /// session's checkpoint is saved; the requests are kept and resume in the foreground. The grant
  /// never sets `isForeground`. A second call while one lasts returns `.stopped` at once.
  public func runListenerRequestsInBackground(
    for identity: AdSkipEpisodeIdentity,
    onProgress: @escaping @Sendable (ListenerGrantProgress) -> Void
  ) async -> ListenerGrantReport {
    guard listenerGrant == nil else { return ListenerGrantReport(ending: .stopped) }
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        // Requests already queued run under the grant too, so they count toward it.
        let queued = requests.filter { $0 != identity }
        listenerGrant = ListenerGrant(
          covered: queued + [identity], onProgress: onProgress, continuation: continuation)
        if Task.isCancelled { listenerGrant?.end(.stopped) }
        // The first progress report starts the idle timer.
        request(identity)
        settleListenerGrant()
        reportListenerGrantProgress()
      }
    } onCancel: {
      Task { await self.stopListenerGrant() }
    }
  }

  /// Whether a listener grant is in progress.
  public var isHoldingListenerGrant: Bool { listenerGrant != nil }

  /// Adds a request to the grant in progress, if any.
  func joinListenerGrant(_ identity: AdSkipEpisodeIdentity) {
    guard var grant = listenerGrant, grant.ending == nil, grant.covered.contains(identity) == false
    else { return }
    grant.covered.append(identity)
    listenerGrant = grant
  }

  /// Ends the grant once it is over. Called from `pump()`, before its guards, and wherever a
  /// request is withdrawn.
  func settleListenerGrant() {
    guard var grant = listenerGrant else { return }
    if grant.ending != nil {
      // A background session stops at a checkpoint first; its `finish` settles again.
      if let running, running.claimant == .session, isForeground == false { return }
      completeListenerGrant()
      return
    }
    // Before the first sweep a complete transcript is not known yet, nor perhaps the episode.
    guard hasSwept else { return }
    if grant.isRequestOwed {
      grant.isRequestOwed = false
      listenerGrant = grant
      for identity in grant.covered where requests.contains(identity) == false {
        request(identity)
      }
      // A request settles again from `pump()`, and may have ended the grant.
      guard let current = listenerGrant, current.ending == nil else { return }
      grant = current
    }
    let isPending = grant.covered.contains { requests.contains($0) }
    guard isPending == false else { return }
    let isAllComplete = grant.covered.allSatisfy { summaries[$0]?.state == .complete }
    listenerGrant?.end(isAllComplete ? .finished : .dropped)
    completeListenerGrant()
  }

  /// Calls the grant's `onProgress` when what it would report has changed, and restarts the idle
  /// timer when the work has moved. Called from `publish()`.
  func reportListenerGrantProgress() {
    guard var grant = listenerGrant, grant.ending == nil else { return }
    var total = 0.0
    for identity in grant.covered {
      let fraction: Double
      let isWithdrawn = grant.isRequestOwed == false && requests.contains(identity) == false
      if summaries[identity]?.state == .complete || isWithdrawn {
        fraction = 1
      } else {
        fraction = max(grant.best[identity] ?? 0, summaries[identity]?.covered ?? 0)
      }
      grant.best[identity] = fraction
      total += fraction
    }
    let progress = ListenerGrantProgress(
      episodes: grant.covered.count, completedFraction: total, isHeld: isAllowed == false)
    guard progress != grant.lastProgress else { return }
    let hasMoved =
      progress.episodes != grant.lastProgress?.episodes
      || progress.completedFraction != grant.lastProgress?.completedFraction
    grant.lastProgress = progress
    listenerGrant = grant
    if hasMoved { restartGrantIdleTimer() }
    grant.onProgress(progress)
  }

  private func restartGrantIdleTimer() {
    guard var grant = listenerGrant else { return }
    grant.idleTimer?.cancel()
    grant.idleGeneration += 1
    let generation = grant.idleGeneration
    let limit = dependencies.grantIdleLimit
    let sleep = dependencies.sleep
    grant.idleTimer = Task { [weak self] in
      do { try await sleep(limit) } catch { return }
      await self?.grantIdleLimitReached(generation)
    }
    listenerGrant = grant
  }

  private func grantIdleLimitReached(_ generation: Int) {
    guard let grant = listenerGrant, grant.ending == nil, grant.idleGeneration == generation
    else { return }
    endListenerGrant(.stalled)
  }

  /// Cancellation: expiry or the listener's cancel from the Live Activity.
  private func stopListenerGrant() {
    endListenerGrant(.stopped)
  }

  /// A background session stops at a checkpoint and the grant returns once it is saved; a
  /// foreground session keeps running.
  private func endListenerGrant(_ ending: ListenerGrantReport.Ending) {
    guard listenerGrant != nil else { return }
    listenerGrant?.end(ending)
    if let running, running.claimant == .session, isForeground == false {
      running.task.cancel()
    } else {
      completeListenerGrant()
    }
  }

  private func completeListenerGrant() {
    guard let grant = listenerGrant else { return }
    listenerGrant = nil
    grant.idleTimer?.cancel()
    let completed = grant.covered.filter { summaries[$0]?.state == .complete }.count
    let dropped = grant.covered.filter {
      summaries[$0]?.state != .complete && requests.contains($0) == false
    }.count
    grant.continuation.resume(
      returning: ListenerGrantReport(
        ending: grant.ending ?? .finished, completed: completed, dropped: dropped))
    // A session that ran under the grant stops now, as it would have on backgrounding.
    checkpointIfNotLive()
  }
}
