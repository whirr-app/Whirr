import Testing

@testable import PlayerCore

/// An engine clock that jumps to the start of the file, or reports a wrapped negative time, without
/// a seek of ours must not move the playhead or reach progress: the snapped value would be saved
/// and synced as the listener's position. Observed on the CarPlay route under iOS 27.
@Suite struct PlayerClockGuardTests {
  /// 2^32 samples at 48 kHz, the size of the wrap seen on the CarPlay route.
  private static let wrap: Double = 4_294_967_296 / 48_000

  @Test func aSnapToZeroWhilePlayingIsDroppedAndSeeksBack() throws {
    var reducer = try Self.playingReducer(at: 1_647)

    let result = reducer.handle(.positionUpdated(generation: 1, localOffset: 0), now: 1)

    #expect(result.progressEvents.isEmpty)
    #expect(Self.seeks(in: result) == [1_647])
    #expect(reducer.state.globalPosition == 1_647)
  }

  @Test func aWrappedNegativeReadingIsDroppedAndSeeksBack() throws {
    var reducer = try Self.playingReducer(at: 1_647)

    let result = reducer.handle(.positionUpdated(generation: 1, localOffset: 1_647.5 - Self.wrap), now: 1)

    #expect(result.progressEvents.isEmpty)
    #expect(Self.seeks(in: result) == [1_647])
    #expect(reducer.state.globalPosition == 1_647)
  }

  @Test func aPausedItemSnappedToZeroIsPutBackOnTheFirstTickAfterPlay() throws {
    var reducer = try Self.playingReducer(at: 1_647)
    _ = reducer.handle(.pause, now: 2)
    _ = reducer.handle(.play, now: 3)

    // The periodic observer fires as playback starts, reporting where the engine really is.
    let result = reducer.handle(.positionUpdated(generation: 1, localOffset: 0), now: 3)

    #expect(result.progressEvents.allSatisfy { $0.currentTime == 1_647 })
    #expect(Self.seeks(in: result) == [1_647])
    #expect(reducer.state.globalPosition == 1_647)
  }

  @Test func theTickAfterARecoveryLandsNormally() throws {
    var reducer = try Self.playingReducer(at: 1_647)
    _ = reducer.handle(.positionUpdated(generation: 1, localOffset: 0), now: 1)
    _ = reducer.handle(.ready(generation: 1), now: 1.2)

    let result = reducer.handle(.positionUpdated(generation: 1, localOffset: 1_647.5), now: 1.5)

    #expect(Self.seeks(in: result).isEmpty)
    #expect(reducer.state.globalPosition == 1_647.5)
  }

  @Test func recoveriesStopAfterThreeInARowButTheReadingIsStillDropped() throws {
    var reducer = try Self.playingReducer(at: 1_647)
    var seeks: [Double] = []
    for step in 0..<4 {
      let now = 1 + Double(step)
      let result = reducer.handle(.positionUpdated(generation: 1, localOffset: 0), now: now)
      seeks += Self.seeks(in: result)
      #expect(result.progressEvents.isEmpty)
      _ = reducer.handle(.ready(generation: 1), now: now + 0.5)
    }

    #expect(seeks == [1_647, 1_647, 1_647])
    #expect(reducer.state.globalPosition == 1_647)
  }

  @Test func anAcceptedReadingResetsTheRecoveryCount() throws {
    var reducer = try Self.playingReducer(at: 1_647)
    for step in 0..<3 {
      let now = 1 + Double(step)
      _ = reducer.handle(.positionUpdated(generation: 1, localOffset: 0), now: now)
      _ = reducer.handle(.ready(generation: 1), now: now + 0.5)
    }
    _ = reducer.handle(.positionUpdated(generation: 1, localOffset: 1_647.5), now: 4.5)

    let result = reducer.handle(.positionUpdated(generation: 1, localOffset: 0), now: 5)

    #expect(Self.seeks(in: result) == [1_647.5])
  }

  @Test func aListenerSeekNearTheStartIsAccepted() throws {
    var reducer = try Self.playingReducer(at: 1_647)
    _ = reducer.handle(.seek(toGlobalOffset: 0.3), now: 1)

    let landing = reducer.handle(.positionUpdated(generation: 1, localOffset: 0.3), now: 1.2)
    let next = reducer.handle(.positionUpdated(generation: 1, localOffset: 0.4), now: 1.3)

    #expect(Self.seeks(in: landing).isEmpty)
    #expect(Self.seeks(in: next).isEmpty)
    #expect(reducer.state.globalPosition == 0.4)
  }

  @Test func aReadingAtZeroEarlyInTheFileIsAccepted() throws {
    var reducer = try Self.playingReducer(at: 20)

    let result = reducer.handle(.positionUpdated(generation: 1, localOffset: 0.1), now: 1)

    #expect(Self.seeks(in: result).isEmpty)
    #expect(reducer.state.globalPosition == 0.1)
  }

  @Test func aSmallNegativeReadingAtTheFileStartIsIgnoredWithoutASeek() throws {
    var reducer = try Self.playingReducer(at: 1)

    let result = reducer.handle(.positionUpdated(generation: 1, localOffset: -0.05), now: 1)

    #expect(result.progressEvents.isEmpty)
    #expect(Self.seeks(in: result).isEmpty)
    #expect(reducer.state.globalPosition == 1)
  }

  /// The queue advances to the next file before `trackFinished` reaches the reducer, so the new
  /// file's first tick can arrive against the finished track. Seeking the new file to the old
  /// file's offset would be wrong; dropping the tick is enough.
  @Test func theNextFilesClockBeforeTrackFinishedIsDroppedWithoutASeek() throws {
    let timeline = try PlaybackTimeline(tracks: [
      PlaybackTrack(index: 0, duration: 100), PlaybackTrack(index: 1, duration: 100),
    ])
    var reducer = Self.playingReducer(item: PlayerItem(id: "two-files", timeline: timeline), at: 99)

    let early = reducer.handle(.positionUpdated(generation: 1, localOffset: 0.2), now: 1)
    let finished = reducer.handle(.trackFinished(generation: 1), now: 1.1)

    #expect(early.progressEvents.isEmpty)
    #expect(Self.seeks(in: early).isEmpty)
    #expect(reducer.state.currentTrackIndex == 1)
    #expect(finished.progressEvents.allSatisfy { $0.currentTime >= 99 })
  }

  @Test func aSnapToZeroInTheLastFilesFinalSecondsIsStillRecovered() throws {
    var reducer = try Self.playingReducer(at: 3_595)

    let result = reducer.handle(.positionUpdated(generation: 1, localOffset: 0), now: 1)

    #expect(Self.seeks(in: result) == [3_595])
  }

  // MARK: - Helpers

  private static func playingReducer(at position: Double) throws -> PlayerReducer {
    let timeline = try PlaybackTimeline(tracks: [PlaybackTrack(index: 0, duration: 3_600)])
    return playingReducer(item: PlayerItem(id: "one-file", timeline: timeline), at: position)
  }

  private static func playingReducer(item: PlayerItem, at position: Double) -> PlayerReducer {
    var reducer = PlayerReducer(now: 0)
    reducer.isSmartRewindEnabled = false
    _ = reducer.handle(.load(item: item, initialGlobalPosition: position, rate: 1), now: 0)
    _ = reducer.handle(.ready(generation: 1), now: 0)
    _ = reducer.handle(.play, now: 0)
    return reducer
  }

  private static func seeks(in result: PlayerStepResult) -> [Double] {
    result.effects.compactMap {
      if case .seekEngine(let localOffset) = $0 { return localOffset }
      return nil
    }
  }
}
