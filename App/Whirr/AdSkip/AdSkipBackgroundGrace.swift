import AppModel
import UIKit

/// Lets ad skip run on after the listener leaves Whirr, for as long as iOS allows. Leaving asks
/// for the background time iOS grants any app; analysis keeps draining under it, and the time is
/// handed back once nothing is left. If the time runs out first, analysis is paused before the
/// process can be suspended mid-unit, since a unit frozen there can come back as a failure. Audio
/// and a continued transcript keep the process alive, so while either runs analysis is left
/// running. Playback starting in the background lifts the pause, as do the next activation and any
/// power or thermal change.
@MainActor
final class AdSkipBackgroundGrace {
  struct Hooks {
    /// Asks for background time, calling `expired` when it runs out; nil if refused.
    var begin: @MainActor (_ expired: @escaping @MainActor () -> Void) -> UIBackgroundTaskIdentifier?
    var end: @MainActor (UIBackgroundTaskIdentifier) -> Void
    /// Returns once analysis has nothing left to do, or cannot run.
    var drain: @MainActor () async -> Void
    var pause: @MainActor () async -> Void
    /// Allows analysis again as far as power and heat permit.
    var resume: @MainActor () async -> Void
    /// Whether something else keeps the process awake: playback or a continued transcript.
    var isKeptAwake: @MainActor () -> Bool
  }

  private let hooks: Hooks
  private var token: UIBackgroundTaskIdentifier?
  /// Bumped by every leave and return, so a drain that outlives its grace ends nothing.
  private var generation = 0
  private var isPaused = false

  init(hooks: Hooks) {
    self.hooks = hooks
  }

  func didEnterBackground() {
    guard token == nil else { return }
    generation += 1
    let current = generation
    token = hooks.begin { [weak self] in self?.expire(current) }
    guard token != nil else { return }
    Task {
      await hooks.drain()
      finish(current)
    }
  }

  func willEnterForeground() {
    generation += 1
    // Activation re-emits the analysis conditions, which lifts the pause.
    isPaused = false
    release()
  }

  /// Audio keeps the process awake from here, so analysis may run again.
  func playbackStarted() {
    guard isPaused else { return }
    isPaused = false
    Task { await hooks.resume() }
  }

  private func expire(_ expired: Int) {
    guard expired == generation, token != nil else { return }
    generation += 1
    let current = generation
    Task {
      // A return before this runs leaves analysis alone.
      if current == generation, hooks.isKeptAwake() == false {
        isPaused = true
        await hooks.pause()
      }
      release()
    }
  }

  private func finish(_ finished: Int) {
    guard finished == generation else { return }
    release()
  }

  private func release() {
    guard let token else { return }
    self.token = nil
    hooks.end(token)
  }
}

extension AdSkipBackgroundGrace {
  /// Follows the app's background and foreground transitions for the life of the process.
  static func start(coordinator: AdSkipCoordinator) {
    let player = PlaybackHardware.shared.player
    let grace = AdSkipBackgroundGrace(
      hooks: Hooks(
        begin: { expired in
          let application = UIApplication.shared
          let identifier = application.beginBackgroundTask(withName: "Ad skip") {
            MainActor.assumeIsolated { expired() }
          }
          return identifier == .invalid ? nil : identifier
        },
        end: { UIApplication.shared.endBackgroundTask($0) },
        drain: { await coordinator.drainBacklog() },
        pause: { await coordinator.suspendForExpiry() },
        resume: { await coordinator.setAllowed(AdSkipAnalysisConditions.isAllowed()) },
        isKeptAwake: { player.isPlaybackIntended || ContinuedTranscription.live?.task != nil }))
    let center = NotificationCenter.default
    observers = [
      center.addObserver(
        forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
      ) { _ in MainActor.assumeIsolated { grace.didEnterBackground() } },
      center.addObserver(
        forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
      ) { _ in MainActor.assumeIsolated { grace.willEnterForeground() } },
    ]
    let intents = Observations { player.isPlaybackIntended }
    playing = Task {
      for await isPlaying in intents where isPlaying { grace.playbackStarted() }
    }
  }

  /// Held for the life of the process.
  private static var observers: [any NSObjectProtocol] = []
  private static var playing: Task<Void, Never>?
}
