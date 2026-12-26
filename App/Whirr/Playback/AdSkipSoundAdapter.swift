import AVFoundation
import PlayerCore

/// One subscriber for the lifetime of the playback hardware, independent of player views.
@MainActor
final class AdSkipSoundAdapter {
  private let defaults: UserDefaults
  private let prepare: () -> Void
  private let play: (Float) -> Void
  private let dip: () -> Void
  private var observation: Task<Void, Never>?
  private var preparedForPlayback = false

  /// `dip` lowers the programme for as long as the chime sounds.
  init(
    defaults: UserDefaults, prepare: @escaping () -> Void, play: @escaping (Float) -> Void,
    dip: @escaping () -> Void
  ) {
    self.defaults = defaults
    self.prepare = prepare
    self.play = play
    self.dip = dip
  }

  convenience init(player: SharedPlaybackController, defaults: UserDefaults, setDip: @escaping (Double) -> Void) {
    let chime = AdSkipChimePlayer()
    self.init(
      defaults: defaults, prepare: chime.prepare, play: chime.play, dip: SkipSoundDip(apply: setDip).run)
    let events = player.progressEvents
    observation = Task { [weak self] in
      for await event in events {
        guard let self else { return }
        self.handle(event, state: player.state)
      }
    }
  }

  deinit { observation?.cancel() }

  func preview() {
    guard !AVAudioSession.sharedInstance().isOtherAudioPlaying else { return }
    play(1)
    dip()
  }

  func handle(_ event: PlaybackProgressEvent, state: PlayerState) {
    guard state.isPlaybackIntended, let item = state.item,
      item.id == event.itemId, item.episodeID == event.episodeID
    else {
      preparedForPlayback = false
      return
    }

    // Prepare only during playback. Preparing on app launch can activate the audio session.
    if event.phase == .playing {
      guard !preparedForPlayback, item.episodeID != nil, !item.isStreaming else { return }
      preparedForPlayback = true
      if enabled { prepare() }
      return
    }

    // PlayerCore reports one seek per joined break. Post-roll completions report .ended.
    guard event.phase == .seeking, event.skippedRange != nil, enabled else { return }
    play(Float(state.volume))
    dip()
  }

  private var enabled: Bool {
    AdSkipPreference.isEnabled(in: defaults) && AdSkipPreference.isSoundEnabled(in: defaults)
  }
}
