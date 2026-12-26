import Persistence
import SyncEngine

/// Only observes the loaded stream. The session owner checks identity and
/// generation again before entering the shared operation tail.
@MainActor final class PlaybackDownloadPromotion {
  typealias Phase = PlaybackModel.Phase
  private let downloadReading: (any DownloadReading)?
  private var observation: Task<Void, Never>?
  private var deferredPromotion: (@MainActor () async -> Void)?
  /// The local session the coordinator prepared for this load. It prepares one only once, so a swap
  /// put off by `canPromote` finds it here.
  var preparedCopy: PreparedPlayback?
  private var stalledAt: ContinuousClock.Instant?
  /// After a stall the player ignores a call, unplugged headphones, a lock-screen pause and an expired
  /// sleep timer, so sound may come back only within this time.
  private static let stallRecoveryLimit: Duration = .seconds(2)
  /// Only a title meant to be playing can stall, so just after one the local copy is its recovery.
  var recoversFromStall: Bool {
    guard let stalledAt else { return false }
    return stalledAt.duration(to: now()) <= Self.stallRecoveryLimit
  }

  /// Replaced by tests, which would otherwise have to wait.
  var now: @MainActor () -> ContinuousClock.Instant = { .now }

  init(downloadReading: (any DownloadReading)?) {
    self.downloadReading = downloadReading
  }

  deinit { observation?.cancel() }

  func observe(
    streaming context: LoadedPlaybackContext?,
    onCompletion: @escaping @MainActor (LoadedPlaybackContext) async -> Void
  ) {
    observation?.cancel()
    observation = nil
    forgetPreparedCopy()
    guard let context, let downloadReading else { return }
    if let episodeID = context.episodeID {
      let key = EpisodeDownloadKey(itemID: context.itemID, episodeID: episodeID)
      let stream = downloadReading.observeEpisodeDownloadPresence()
      observation = Task {
        for await presence in stream {
          guard !Task.isCancelled else { return }
          if presence[key] == .completed { await onCompletion(context) }
        }
      }
    } else {
      let stream = downloadReading.observeItemDownloadStatus(itemId: context.itemID)
      observation = Task {
        for await status in stream {
          guard !Task.isCancelled else { return }
          if status == .completed { await onCompletion(context) }
        }
      }
    }
  }

  func forgetPreparedCopy() {
    deferredPromotion = nil
    preparedCopy = nil
  }

  func canPromote(in phase: Phase, retry: @escaping @MainActor () async -> Void) -> Bool {
    if Self.isDeferringPhase(phase) {
      deferredPromotion = retry
      return false
    }
    return Self.isPromotionPhase(phase)
  }

  /// A completion observed while the player is unsettled is held until the first settled phase.
  /// `.seeking` is held so a promotion and a scrub do not reposition against each other.
  /// `.preparing` is PlayerCore's gapless auto-advance window, and swapping the item there would
  /// add a gap. Either way the swap happens just after the boundary. Any other ineligible phase
  /// (idle, ended, either error) means the listen is not continuing, so the deferral is dropped.
  func phaseChanged(_ nextPhase: Phase) {
    if nextPhase != .stalled { stalledAt = nil } else if stalledAt == nil { stalledAt = now() }
    guard Self.isDeferringPhase(nextPhase) == false else { return }
    guard Self.isPromotionPhase(nextPhase) else {
      deferredPromotion = nil
      return
    }
    guard let deferred = deferredPromotion else { return }
    deferredPromotion = nil
    Task { await deferred() }
  }

  /// The phases a completion waits out rather than being discarded by. Keep it narrow: a phase
  /// belongs here only if the same listen is expected to settle back into an eligible one.
  private static func isDeferringPhase(_ phase: Phase) -> Bool {
    phase == .seeking || phase == .preparing
  }

  private static func isPromotionPhase(_ phase: Phase) -> Bool {
    switch phase {
    case .playing, .paused, .buffering, .stalled: return true
    case .idle, .preparing, .seeking, .recoverableError, .unrecoverableError, .ended: return false
    }
  }
}
