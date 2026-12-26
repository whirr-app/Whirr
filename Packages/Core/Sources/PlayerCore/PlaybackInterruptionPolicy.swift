/// Plain playback-interruption signal (ARCHITECTURE.md §4), decoupled from AVFoundation so
/// `PlaybackInterruptionPolicy` stays Foundation-only and independently testable. Only the
/// App-target `AVAudioSession` notification adapter constructs one, mapped from a real
/// `AVAudioSession.interruptionNotification`'s `userInfo`.
public enum PlaybackInterruptionEvent: Sendable, Equatable {
  case began
  case ended(shouldResume: Bool)
}

/// Pure interruption policy (ARCHITECTURE.md §4): pause on interruption; resume only when the
/// system supplies `shouldResume` and playback was active beforehand; never auto-resume after a
/// user pause. Foundation-only. Driven by the `PlaybackInterruptionEvent`s the App-target adapter
/// produces plus the phase/item-id read from `PlaybackControlling.state` at delivery.
///
/// The caller carries out `.pause`/`.resume` through the same `PlayerIntent`s as on-screen and
/// remote controls; this type never touches `PlayerController`/`AudioEngine`.
public struct PlaybackInterruptionPolicy: Sendable, Equatable {
  public enum Action: Sendable, Equatable {
    case pause
    case resume
    case none
  }

  /// The id of the item this interruption paused, tracked so a late/stale event belonging to an
  /// item a subsequent `PlayerIntent.load` has since displaced never resolves against the new one.
  /// `nil` whenever no interruption is currently being tracked.
  private var interruptedItemId: String?
  private var shouldResumeOnEnd = false

  public init() {}

  public mutating func handle(
    _ event: PlaybackInterruptionEvent, phase: PlayerPhase, itemId: String?, isPlaybackIntended: Bool = false
  )
    -> Action
  {
    switch event {
    case .began:
      // A duplicate finds playback already paused, and leaves the first one's resume decision alone.
      // Playing again since then makes this a new one: the system may never have ended the last.
      guard phase.shouldPauseForAudioLoss(isPlaybackIntended: isPlaybackIntended), let itemId else { return .none }
      interruptedItemId = itemId
      shouldResumeOnEnd = true
      return .pause
    case .ended(let shouldResume):
      defer {
        interruptedItemId = nil
        shouldResumeOnEnd = false
      }
      guard let pendingItemId = interruptedItemId, pendingItemId == itemId else { return .none }
      guard shouldResume, shouldResumeOnEnd else { return .none }
      return .resume
    }
  }

  /// Call whenever the user explicitly pauses, including during an interruption, so playback is
  /// never auto-resumed after a user pause even if the system later reports `shouldResume` for
  /// the interruption active at the time.
  public mutating func userDidPause() {
    shouldResumeOnEnd = false
  }

  /// Call when the output the listener was hearing disappears (headphones unplugged, Bluetooth or
  /// CarPlay gone). The system can still end an interruption with `shouldResume`, which would now
  /// resume out of the phone speaker. Only affects the interruption in progress.
  public mutating func outputRouteWasLost() {
    shouldResumeOnEnd = false
  }
}

extension PlayerPhase {
  /// Waiting for audio is interruptible only while a play request remains outstanding.
  func shouldPauseForAudioLoss(isPlaybackIntended: Bool) -> Bool {
    switch self {
    case .playing: true
    case .preparing, .buffering, .seeking: isPlaybackIntended
    default: mayRecoverUnasked && isPlaybackIntended
    }
  }

  /// A refused credential is renewed and the item reloaded without the listener doing anything, so
  /// what they ask for meanwhile has to count.
  var mayRecoverUnasked: Bool {
    guard case .failed(let failure) = self else { return false }
    return failure.isAuthenticationFailure
  }
}
