import Observation
import PlayerCore
import SyncEngine

@MainActor @Observable final class PlaybackAudioEnhancements {
  let player: any PlaybackControlling
  @ObservationIgnored var loadedContext: () -> LoadedPlaybackContext? = { nil }
  /// Detected ad ranges (`PlaybackAudioEnhancements+SkipRanges.swift`); nil when ad skipping is not composed.
  @ObservationIgnored let skipRanges: (any PlaybackSkipRangeSource)?
  @ObservationIgnored var loadedSkipRequest: PlaybackSkipRangeRequest?
  /// The device's time-saved totals (`TimeSaved.swift`); nil when they are not composed.
  @ObservationIgnored let timeSaved: (any TimeSavedRecording)?
  /// The most recent skip of the loaded item, for the receipt; cleared by Undo and by a new load.
  var lastSkip: PlaybackSkipReceipt?
  /// Whether the loaded local file is being checked for ads, or why it waits; `.none` otherwise.
  var adAnalysisStatus: PlaybackAdAnalysisStatus = .none
  /// The loaded episode's ad breaks, as the player will skip them; nil when there are none, for a
  /// stream, a book, or nothing loaded. Cleared on every change of source, so it is always the
  /// loaded item's (`loadedItemID`, `loadedEpisodeID`). Only the in-app player draws them.
  var adBreaks: AdSkipBreaks?
  /// Keep the restored marks through preparation until the first file-specific answer, even
  /// when that answer is empty. Subsequent range refreshes leave the live marks in charge.
  var isAwaitingAdBreaks = false

  /// The ranges last sent to the player, and those undone since, from which `adBreaks` is built.
  @ObservationIgnored var servedSkipRanges: [PlayerSkipRange] = []
  @ObservationIgnored var undoneSkipRanges: [PlayerSkipRange] = []
  /// What the speed card says about Trim Silences for the loaded episode.
  var trimStatus: PlaybackTrimStatus = .off
  @ObservationIgnored var trim: PlaybackTrimDependencies?
  /// Whether the loaded item has had its trim plan adopted; false between loads.
  @ObservationIgnored var hasLoadedTrimTarget = false
  /// The loaded file, when it is one Trim Silences can cut.
  @ObservationIgnored var loadedTrimRequest: PlaybackSkipRangeRequest?
  /// The map PlayerCore holds for the loaded item.
  @ObservationIgnored var loadedTrimMap: PlayerTrimMap?
  @ObservationIgnored var trimSavedThisEpisode: Double = 0
  @ObservationIgnored var trimTask: Task<Void, Never>?
  @ObservationIgnored var trimObservationTasks: [Task<Void, Never>] = []
  @ObservationIgnored var skipRangeTask: Task<Void, Never>?
  @ObservationIgnored var skipRangeChangesTask: Task<Void, Never>?
  @ObservationIgnored var analysisStatusTask: Task<Void, Never>?
  @ObservationIgnored var analysisStatusChangesTask: Task<Void, Never>?

  init(
    player: any PlaybackControlling, skipRanges: (any PlaybackSkipRangeSource)?,
    timeSaved: (any TimeSavedRecording)?, trim: PlaybackTrimDependencies?
  ) {
    self.player = player
    self.skipRanges = skipRanges
    self.timeSaved = timeSaved
    self.trim = trim
  }

  func reset(isUnload: Bool) {
    resetSkipRanges(isUnload: isUnload)
    resetTrim()
    timeSaved?.flush()
  }

  func ingest(_ event: PlaybackProgressEvent) {
    noteSkip(in: event)
    noteTrimmed(in: event)
    noteTimeSaved(in: event)
  }

  func rebind(to dependencies: PlaybackTrimDependencies?) {
    for task in trimObservationTasks { task.cancel() }
    trimObservationTasks.removeAll()
    trim = dependencies
    if hasLoadedTrimTarget, let trim {
      observeTrimChanges(trim)
      refreshLoadedTrim()
    }
  }

  deinit {
    skipRangeTask?.cancel()
    skipRangeChangesTask?.cancel()
    analysisStatusTask?.cancel()
    analysisStatusChangesTask?.cancel()
    trimTask?.cancel()
    for task in trimObservationTasks { task.cancel() }
  }
}
