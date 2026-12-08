import AVFoundation
import Combine
import PlayerCore

/// Pauses playback when the system output volume reaches zero, as a hardware player does. There is
/// deliberately no setting and no resume on raising the volume: muting is read as the listener
/// stopping, and playing again is an explicit act.
///
/// Sends through the shared controller, so the pause counts as the user's own and a later
/// interruption ending with `shouldResume` does not restart it (`SharedPlaybackController`). Only
/// the system volume is observed: the player's own `volume` (fades, Voice Boost) never reaches it,
/// and a car or speaker that keeps its own volume never reports zero.
@MainActor
final class MutedVolumePauseAdapter {
  private let player: any PlaybackControlling
  private var subscription: AnyCancellable?

  /// `volumes` must deliver on the main thread. The production stream is the shared session's
  /// `outputVolume`, received on the main queue, since KVO posts on whichever thread changed it.
  init(player: any PlaybackControlling, volumes: AnyPublisher<Float, Never>) {
    self.player = player
    subscription = volumes.sink { [weak self] volume in
      MainActor.assumeIsolated { self?.handle(volume: volume) }
    }
  }

  convenience init(player: any PlaybackControlling) {
    self.init(
      player: player,
      volumes: AVAudioSession.sharedInstance()
        .publisher(for: \.outputVolume, options: [.new])
        .receive(on: DispatchQueue.main)
        .eraseToAnyPublisher())
  }

  private func handle(volume: Float) {
    guard volume <= 0, player.state.isPlaybackIntended else { return }
    player.send(.pause)
  }
}
