import Combine
import PlayerCore
import Testing

@testable import Whirr

/// Covers `MutedVolumePauseAdapter`, fed output-volume readings from a test subject rather than
/// the shared `AVAudioSession`: a reading of zero while playback is intended pauses through the
/// same `PlayerIntent.pause` the on-screen control sends; nothing else does.
@MainActor
@Suite("MutedVolumePauseAdapter")
struct MutedVolumePauseAdapterTests {

  private static func state(intended: Bool) -> PlayerState {
    let timeline = try! PlaybackTimeline(tracks: [PlaybackTrack(index: 0, duration: 100)])
    var state = PlayerState(
      phase: intended ? .playing : .paused, item: PlayerItem(id: "item-1", timeline: timeline),
      currentTrackIndex: 0, globalPosition: 10, rate: 1.0)
    state.isPlaybackIntended = intended
    return state
  }

  @Test("volume reaching zero while playing pauses")
  func zeroWhilePlayingPauses() {
    let volumes = PassthroughSubject<Float, Never>()
    let player = FakeAdapterPlaybackControlling()
    player.state = Self.state(intended: true)
    let adapter = MutedVolumePauseAdapter(player: player, volumes: volumes.eraseToAnyPublisher())

    volumes.send(0)

    #expect(player.sentIntents == [.pause])
    withExtendedLifetime(adapter) {}
  }

  @Test("volume reaching zero while paused sends nothing")
  func zeroWhilePausedIsIgnored() {
    let volumes = PassthroughSubject<Float, Never>()
    let player = FakeAdapterPlaybackControlling()
    player.state = Self.state(intended: false)
    let adapter = MutedVolumePauseAdapter(player: player, volumes: volumes.eraseToAnyPublisher())

    volumes.send(0)

    #expect(player.sentIntents.isEmpty)
    withExtendedLifetime(adapter) {}
  }

  @Test("a non-zero volume change while playing sends nothing")
  func nonZeroWhilePlayingIsIgnored() {
    let volumes = PassthroughSubject<Float, Never>()
    let player = FakeAdapterPlaybackControlling()
    player.state = Self.state(intended: true)
    let adapter = MutedVolumePauseAdapter(player: player, volumes: volumes.eraseToAnyPublisher())

    volumes.send(0.0625)
    volumes.send(0.5)

    #expect(player.sentIntents.isEmpty)
    withExtendedLifetime(adapter) {}
  }

  @Test("raising the volume after a mute does not resume")
  func raisingAfterMuteDoesNotResume() {
    let volumes = PassthroughSubject<Float, Never>()
    let player = FakeAdapterPlaybackControlling()
    player.state = Self.state(intended: true)
    let adapter = MutedVolumePauseAdapter(player: player, volumes: volumes.eraseToAnyPublisher())

    volumes.send(0)
    player.state = Self.state(intended: false)
    volumes.send(0.25)

    #expect(player.sentIntents == [.pause])
    withExtendedLifetime(adapter) {}
  }

  @Test("readings after deallocation reach no one")
  func deallocationStopsObserving() {
    let volumes = PassthroughSubject<Float, Never>()
    let player = FakeAdapterPlaybackControlling()
    player.state = Self.state(intended: true)
    var adapter: MutedVolumePauseAdapter? = MutedVolumePauseAdapter(
      player: player, volumes: volumes.eraseToAnyPublisher())

    adapter = nil
    volumes.send(0)

    #expect(player.sentIntents.isEmpty)
    #expect(adapter == nil)
  }
}
