extension PlayerReducer {
  /// Seeks back in a row before the reducer stops fighting the engine. A clock that stays broken
  /// then only has its readings dropped, rather than looping seeks.
  static let maximumClockRecoveries = 3

  /// How close to the end of a file that has a successor the trusted position may be for a reading
  /// at the file start to be the next file's clock. The queue advances the instant a file ends,
  /// before `trackFinished` reaches the reducer, so the next file can tick against the finished
  /// one. Covers the 2 s background tick at the fastest rate with room to spare.
  static let trackHandoverWindow: Double = 10

  /// Drops a position report the engine could not have reached without a seek of ours, and puts
  /// the engine back where the reducer trusts it to be. Returns nil for a report to process as
  /// usual. A seek in flight is left to the seek-landing gate, which already distrusts every tick
  /// until one reaches the target.
  mutating func rejectingImplausibleClock(localOffset: Double) -> PlayerStepResult? {
    guard outstandingSeekTarget == nil, let item = state.item, let trackIndex = state.currentTrackIndex,
      let track = item.timeline.tracks.first(where: { $0.index == trackIndex }),
      let trackStart = item.timeline.globalOffset(forTrackIndex: trackIndex, localOffset: 0)
    else { return nil }

    let trusted = state.globalPosition - trackStart
    switch EngineClockReading(localOffset: localOffset, trustedLocalOffset: trusted) {
    case .valid:
      consecutiveClockRecoveries = 0
      return nil
    case .ignore:
      return PlayerStepResult()
    case .recover:
      let hasNextTrack = item.timeline.tracks.last?.index != trackIndex
      let isHandover = hasNextTrack && trusted >= (track.duration ?? 0) - Self.trackHandoverWindow
      guard isHandover == false, consecutiveClockRecoveries < Self.maximumClockRecoveries else {
        return PlayerStepResult()
      }
      consecutiveClockRecoveries += 1
      // Through the seek-landing gate, so ticks still carrying the bad clock are dropped until the
      // engine is back. The phase is left alone: the listener did not move.
      outstandingSeekTarget = state.globalPosition
      return PlayerStepResult(effects: [.seekEngine(localOffset: trusted)])
    }
  }
}
