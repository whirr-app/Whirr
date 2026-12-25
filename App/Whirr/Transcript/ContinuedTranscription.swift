import AppModel
import BackgroundTasks
import CoreSupport
import Foundation
import Persistence
import UIKit
import os

/// Keeps a transcript the listener asked for going after they leave Whirr: a tap on Transcribe
/// submits a continued-processing task, which shows as a Live Activity and holds the
/// coordinator's listener grant until the requests are done.
@MainActor
enum ContinuedTranscription {
  /// Listed as `com.remoteconcern.whirr.transcript.*` in `BGTaskSchedulerPermittedIdentifiers`;
  /// each submit adds a suffix of its own.
  nonisolated static let identifierPrefix = "com.remoteconcern.whirr.transcript."
  /// `NSProgress` units for one episode's transcript.
  static let unitsPerEpisode: Int64 = 1_000

  private static let log = CoreLogging.logger(category: "Transcript")

  /// Holds the coordinator's listener grant, reporting its progress, until it ends.
  typealias Run =
    @MainActor (@escaping @Sendable (ListenerGrantProgress) -> Void) async ->
    ListenerGrantReport

  /// The task submitted or running, if any: a second tap joins it instead of submitting another.
  private(set) static var live: Live?

  struct Live {
    let identifier: String
    let submittedAt: Date
    var task: BGContinuedProcessingTask?
    var episodes = 1
  }

  /// How long a submitted task may take to start before a later tap submits another: a submit can
  /// be accepted and the task still never run.
  static let startWindow: TimeInterval = 30

  /// Called after every tap that asks for a transcript. Best effort: when the system declines,
  /// the transcript behaves as it always has, stopping at a checkpoint when Whirr is left.
  static func begin(identity: AdSkipEpisodeIdentity?) {
    guard let identity, let coordinator = TranscriptComposition.coordinator else { return }
    begin(
      scheduler: SystemContinuedTranscriptionScheduler(),
      run: { onProgress in
        await coordinator.runListenerRequestsInBackground(for: identity, onProgress: onProgress)
      })
  }

  static func begin(
    scheduler: any ContinuedTranscriptionScheduling,
    run: @escaping Run,
    makeIdentifier: () -> String = { identifierPrefix + UUID().uuidString },
    now: Date = .now
  ) {
    // The coordinator adds the new request to the grant the live task holds.
    if let live, live.task != nil || now.timeIntervalSince(live.submittedAt) < startWindow {
      return
    }
    let identifier = makeIdentifier()
    live = Live(identifier: identifier, submittedAt: now)
    // Registered once per identifier: registering one twice ends the process.
    let isRegistered = scheduler.register(identifier: identifier) { task in
      handle(task, identifier: identifier, run: run)
    }
    guard isRegistered else {
      log.error("Continued transcription was not registered")
      live = nil
      return
    }
    let title = title(episodes: 1)
    Task {
      do {
        try await scheduler.submit(identifier: identifier, title: title, subtitle: subtitle)
      } catch {
        log.error("Continued transcription was not submitted: \(describe(error), privacy: .public)")
        if live?.identifier == identifier, live?.task == nil { live = nil }
      }
    }
  }

  // MARK: - The task

  private static func handle(
    _ task: BGContinuedProcessingTask, identifier: String,
    run: @escaping Run
  ) {
    guard live?.identifier == identifier, live?.task == nil else {
      task.setTaskCompleted(success: false)
      return
    }
    live?.task = task
    task.progress.totalUnitCount = unitsPerEpisode
    task.progress.completedUnitCount = 0
    // In order, newest first: the coordinator reports from its own actor.
    let (updates, continuation) = AsyncStream.makeStream(
      of: ListenerGrantProgress.self, bufferingPolicy: .bufferingNewest(1))
    let feed = Task { @MainActor in
      for await progress in updates { apply(progress, identifier: identifier) }
    }
    let work = Task { @MainActor in
      let report = await run { continuation.yield($0) }
      continuation.finish()
      await feed.value
      return report
    }
    Task { @MainActor in
      let report = await work.value
      // An expiry finishes the task itself once the checkpoint is saved.
      guard work.isCancelled == false else { return }
      await finish(identifier: identifier, success: report.ending == .finished)
    }
    task.expirationHandler = {
      Task { @MainActor in
        work.cancel()
        // The grant returns only once a background session's checkpoint is saved; the process
        // may suspend as soon as the task completes. Nothing is rescheduled: the request resumes
        // in the foreground.
        _ = await work.value
        await finish(identifier: identifier, success: false)
      }
    }
  }

  private static func apply(_ progress: ListenerGrantProgress, identifier: String) {
    guard var current = live, current.identifier == identifier, let task = current.task else { return }
    let units = units(for: progress)
    task.progress.totalUnitCount = units.total
    task.progress.completedUnitCount = max(task.progress.completedUnitCount, units.completed)
    if progress.episodes != current.episodes {
      current.episodes = progress.episodes
      live = current
      task.updateTitle(title(episodes: progress.episodes), subtitle: subtitle)
    }
  }

  private static func finish(identifier: String, success: Bool) async {
    guard let current = live, current.identifier == identifier else { return }
    live = nil
    await end(
      success: success, isActive: UIApplication.shared.applicationState == .active,
      pauseAnalysis: { await AdSkipComposition.coordinator?.suspendForExpiry() },
      complete: { current.task?.setTaskCompleted(success: $0) })
  }

  /// Ad skip runs on while the task keeps Whirr awake in the background, and the process may
  /// suspend as soon as the task completes. A unit suspended mid-run can come back as a failure,
  /// so analysis is paused first, as the overnight task's expiry pauses it; the next activation,
  /// power or thermal change lifts the pause.
  static func end(
    success: Bool, isActive: Bool, pauseAnalysis: () async -> Void,
    complete: (Bool) -> Void
  ) async {
    if isActive == false { await pauseAnalysis() }
    complete(success)
  }

  // MARK: - Pure parts

  /// `NSProgress` units: 1,000 an episode, never fewer done than the total allows.
  static func units(for progress: ListenerGrantProgress) -> (total: Int64, completed: Int64) {
    let total = Int64(max(progress.episodes, 1)) * unitsPerEpisode
    let completed = Int64((progress.completedFraction * Double(unitsPerEpisode)).rounded(.down))
    return (total, min(max(completed, 0), total))
  }

  /// No episode title, show or cover: the Lock Screen shows the Live Activity without unlocking
  /// (SECURITY.md rule 21).
  static func title(episodes: Int) -> String {
    episodes <= 1 ? "Transcribing an episode" : "Transcribing \(episodes) episodes"
  }

  static let subtitle = "Whirr"

  /// The error's type and code only.
  private static func describe(_ error: any Error) -> String {
    let error = error as NSError
    return "\(error.domain) \(error.code)"
  }

  /// Ends the live record without a task, for tests.
  static func resetForTesting() { live = nil }
}

/// The two `BGTaskScheduler` calls the task needs, so tests can see what was asked.
protocol ContinuedTranscriptionScheduling: Sendable {
  @MainActor
  func register(
    identifier: String, handler: @escaping @MainActor (BGContinuedProcessingTask) -> Void
  ) -> Bool
  func submit(identifier: String, title: String, subtitle: String) async throws
}

struct SystemContinuedTranscriptionScheduler: ContinuedTranscriptionScheduling {
  @MainActor
  func register(
    identifier: String, handler: @escaping @MainActor (BGContinuedProcessingTask) -> Void
  ) -> Bool {
    BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
      MainActor.assumeIsolated {
        guard let task = task as? BGContinuedProcessingTask else {
          task.setTaskCompleted(success: false)
          return
        }
        handler(task)
      }
    }
  }

  /// Off the main thread, which the iOS 27 submit requires. `.fail`: a task that cannot start now
  /// is no use later, since the transcript runs in the foreground anyway.
  @concurrent
  nonisolated func submit(identifier: String, title: String, subtitle: String) async throws {
    let request = BGContinuedProcessingTaskRequest(
      identifier: identifier, title: title, subtitle: subtitle)
    request.strategy = .fail
    if #available(iOS 27, *) {
      try await BGTaskScheduler.shared.submitTaskRequest(request)
    } else {
      try BGTaskScheduler.shared.submit(request)
    }
  }
}
