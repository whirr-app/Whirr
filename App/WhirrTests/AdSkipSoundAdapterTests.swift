import AVFoundation
import Foundation
import PlayerCore
import Testing

@testable import Whirr

@MainActor
@Suite("Ad skip sound")
struct AdSkipSoundAdapterTests {
  private let ad = PlayerSkipRange(start: 20, end: 90, endsItem: false)

  private func playingEpisode() throws -> PlayerReducer {
    let timeline = try PlaybackTimeline(tracks: [.init(index: 0, duration: 200)])
    let item = PlayerItem(id: "episode", episodeID: "ep", timeline: timeline)
    var reducer = PlayerReducer(now: 0)
    _ = reducer.handle(.load(item: item, initialGlobalPosition: 0, rate: 1.5), now: 0)
    _ = reducer.handle(.ready(generation: 1), now: 0)
    _ = reducer.handle(.play, now: 0)
    return reducer
  }

  private func event(
    _ phase: PlayerPhase, range: PlayerSkipRange? = nil, sequence: Int = 1
  ) -> PlaybackProgressEvent {
    PlaybackProgressEvent(
      sequence: sequence, itemId: "episode", episodeID: "ep", phase: phase, currentTime: 90, listenedDelta: 0,
      skippedRange: range)
  }

  @Test func bundledChime() throws {
    let url = try #require(Bundle.main.url(forResource: "AdSkipChime", withExtension: "wav"))
    let player = try AVAudioPlayer(contentsOf: url)
    #expect(abs(player.duration - 0.5) < 0.001)
  }

  @Test func onlyAdSeeksDuringPlaybackMakeASound() throws {
    let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
    var state = try playingEpisode().state
    var plays = 0
    var preparations = 0
    var dips = 0
    let adapter = AdSkipSoundAdapter(
      defaults: defaults, prepare: { preparations += 1 }, play: { _ in plays += 1 },
      dip: { dips += 1 })
    adapter.handle(event(.seeking, range: ad), state: state)
    #expect(plays == 0)
    defaults.set(true, forKey: AdSkipPreference.key)
    adapter.handle(event(.playing), state: state)
    #expect(preparations == 1)
    adapter.handle(event(.seeking), state: state)
    adapter.handle(event(.ended, range: ad), state: state)
    state.isPlaybackIntended = false
    adapter.handle(event(.seeking, range: ad), state: state)
    state.isPlaybackIntended = true
    state.item = nil
    adapter.handle(event(.seeking, range: ad), state: state)
    state = try playingEpisode().state
    #expect(plays == 0)
    adapter.handle(event(.seeking, range: ad), state: state)
    #expect(plays == 1)
    defaults.set(false, forKey: AdSkipPreference.soundKey)
    adapter.handle(event(.seeking, range: ad, sequence: 2), state: state)
    #expect(plays == 1)
    #expect(dips == 1)
  }

  @Test func joinedBreakPlaysOnceAtTheCurrentFadeLevel() throws {
    let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
    defaults.set(true, forKey: AdSkipPreference.key)
    var levels: [Float] = []
    let adapter = AdSkipSoundAdapter(defaults: defaults, prepare: {}, play: { levels.append($0) }, dip: {})
    var reducer = try playingEpisode()
    let next = PlayerSkipRange(start: 91, end: 120, endsItem: false)
    _ = reducer.handle(.setSkipRanges(itemID: "episode", episodeID: "ep", ranges: [ad, next]), now: 0)
    let skip = reducer.handle(.positionUpdated(generation: 1, localOffset: 20.1), now: 13.4)
    var state = reducer.state
    state.volume = 0.5
    for event in skip.progressEvents {
      adapter.handle(event, state: state)
    }
    #expect(state.globalPosition == 120)
    #expect(levels.count == 1)
    let level = try #require(levels.first)
    #expect(abs(level - 0.5) < 0.001)
  }

  @Test func soundDefaultsOnAndPreviewsOnlyWhenReenabled() throws {
    let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
    var previews = 0
    let model = AdSkipSettingsModel(
      installer: UnavailableSpeechAsset(), network: PathMonitorUnmeteredNetwork(),
      defaults: defaults, previewSound: { previews += 1 }, onInstalled: {}, onForget: {})
    #expect(model.isSoundEnabled)
    model.setSoundEnabled(false)
    #expect(!AdSkipPreference.isSoundEnabled(in: defaults))
    #expect(previews == 0)
    model.setSoundEnabled(true)
    model.setSoundEnabled(true)
    #expect(AdSkipPreference.isSoundEnabled(in: defaults))
    #expect(previews == 1)
  }
}
