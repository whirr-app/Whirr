import CoreSupport

#if DEBUG
  import AdSkip
  import AppModel
  import Foundation
  import Persistence
  import PlayerCore
  import os

  /// A debug-only trigger: requests the listener transcript of
  /// the episode loaded in the player through the real coordinator, before the sheet exists, and
  /// measures it.
  ///
  /// Armed for one launch by `-com.remoteconcern.whirr.transcriptRequest 1`. Once a downloaded
  /// episode is loaded it requests that episode's transcript, then logs a `sample` line every 10 s
  /// and a `session` line when the transcript is complete, fails or stops, to
  /// `AdSkipMeasurements/measurements.jsonl` in mode `T`: counts, seconds and device readings,
  /// never an episode, name or text. The transcript itself is saved as a listener's would be.
  ///
  /// With `-com.remoteconcern.whirr.transcriptFeedOnly 1` as well, it instead reads the episode
  /// through the speech feed with no analyser (the performance plan's run G) and logs one `feed`
  /// line; nothing is requested or saved. `-com.remoteconcern.whirr.transcriptVariant <name>`
  /// applies one `TranscriptBenchmark.Variant` (e.g. `utility`, `lead120`) for the launch and
  /// names it on every line.
  @MainActor
  enum TranscriptDebugTrigger {
    static let key = "com.remoteconcern.whirr.transcriptRequest"
    static let mode = "T"
    static let feedOnlyKey = "com.remoteconcern.whirr.transcriptFeedOnly"
    static let variantKey = "com.remoteconcern.whirr.transcriptVariant"
    static let sampleInterval: Duration = .seconds(10)

    private static let log = CoreLogging.logger(category: "Transcript")

    /// The file the player most recently loaded, until the request is made.
    private static var loadedFile: URL?
    private static var isStarted = false

    /// From the launch argument only, so a Home Screen relaunch is unarmed.
    static func isArmed(in defaults: UserDefaults = .standard) -> Bool {
      defaults.volatileDomain(forName: UserDefaults.argumentDomain)[key] != nil
    }

    /// The variant the launch argument names, if it names one.
    static func variant(in defaults: UserDefaults = .standard) -> TranscriptBenchmark.Variant? {
      (defaults.volatileDomain(forName: UserDefaults.argumentDomain)[variantKey] as? String)
        .flatMap(TranscriptBenchmark.Variant.init(named:))
    }

    static func isFeedOnly(in defaults: UserDefaults = .standard) -> Bool {
      defaults.volatileDomain(forName: UserDefaults.argumentDomain)[feedOnlyKey] != nil
    }

    /// The player's skip-range source, watched for the loaded file when armed.
    static func observing(
      _ source: (any PlaybackSkipRangeSource)?
    ) -> (any PlaybackSkipRangeSource)? {
      guard let source, isArmed() else { return source }
      return LoadedFileObserver(base: source) { url in
        Task { @MainActor in
          guard isStarted == false else { return }
          loadedFile = url
        }
      }
    }

    /// Waits for a loaded downloaded episode, requests it, and measures until it ends. Returns at
    /// once when unarmed.
    static func runIfArmed() async {
      guard isStarted == false, isArmed() else { return }
      TranscriptBenchmark.variant = variant()
      log.notice("Transcript request armed")
      while Task.isCancelled == false {
        if let file = loadedFile, let coordinator = TranscriptComposition.coordinator,
          let database = DatabaseHardware.sharedIfAvailable(),
          let episode = try? await AdSkipComposition.makeLocalEpisodeReader(database: database)
            .localEpisodes().first(where: { $0.fileURL.standardizedFileURL == file.standardizedFileURL })
        {
          isStarted = true
          if isFeedOnly() {
            await measureFeedOnly(fileAt: episode.fileURL)
          } else {
            await measure(episode.identity, coordinator: coordinator)
          }
          return
        }
        try? await Task.sleep(for: .seconds(2))
      }
    }

    private static func measure(
      _ identity: AdSkipEpisodeIdentity, coordinator: EpisodeTranscriptCoordinator
    ) async {
      let recorder = AdSkipMeasurement.Recorder(
        log: .standard(), mode: mode,
        readDevice: { await AdSkipMeasurement.DeviceReading.current() })
      let before = await recorder.readDevice()
      let startMeter = ProcessMeter.read()
      let started = ContinuousClock.now
      let countsBefore = await coordinator.currentCounts()
      func wall() -> Double {
        let elapsed = ContinuousClock.now - started
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
      }
      func covered(_ status: EpisodeTranscriptStatus) -> Double? {
        switch status {
        case .waiting(_, let covered), .generating(let covered), .stopped(let covered): covered
        case .complete: 1
        case .unavailable, .notStarted, .failed: nil
        }
      }

      let changes = await coordinator.statusChanges(of: identity)
      TranscriptBenchmark.arm()
      await coordinator.request(identity)
      log.notice("Transcript request made")
      let latest = LatestStatus()
      let sampler = Task {
        while Task.isCancelled == false {
          try? await Task.sleep(for: sampleInterval)
          guard Task.isCancelled == false else { return }
          var event = recorder.event(
            kind: "sample", outcome: "ok", detail: AdSkipMeasurement.Detail(), wall: wall(),
            cpu: ProcessMeter.read().cpuSeconds - startMeter.cpuSeconds,
            meter: ProcessMeter.read(), before: before, after: await recorder.readDevice())
          event.coveredSeconds = latest.status.flatMap(covered)
          recorder.log.append(event)
        }
      }
      var outcome = "stopped"
      for await status in changes {
        latest.status = status
        switch status {
        case .complete: outcome = "ok"
        case .failed: outcome = "failed"
        case .stopped, .unavailable: outcome = "stopped"
        case .notStarted, .waiting, .generating: continue
        }
        break
      }
      sampler.cancel()

      let benchmark = TranscriptBenchmark.disarm()
      let counts = await coordinator.currentCounts()
      let words = (try? await coordinator.transcript(for: identity))?.words.count
      let end = ProcessMeter.read()
      var event = recorder.event(
        kind: "session", outcome: outcome,
        detail: AdSkipMeasurement.Detail(
          audioSeconds: (try? await coordinator.transcript(for: identity))?.duration),
        wall: wall(), cpu: end.cpuSeconds - startMeter.cpuSeconds, meter: end, before: before,
        after: await recorder.readDevice())
      event.coveredSeconds = latest.status.flatMap(covered)
      event.words = words
      event.sessions = counts.sessions - countsBefore.sessions
      event.holds = counts.holds - countsBefore.holds
      event.checkpoints = counts.checkpoints - countsBefore.checkpoints
      event.joinRepeats = counts.joinRepeatsDropped - countsBefore.joinRepeatsDropped
      event.thermalStateBefore = before.thermalState
      event.variant = TranscriptBenchmark.variant?.name
      event.finalResults = counts.finalResults - countsBefore.finalResults
      event.saves = counts.saves - countsBefore.saves
      event.saveSeconds = counts.saveSeconds - countsBefore.saveSeconds
      event.maxSaveSeconds = counts.maxSaveSeconds
      if let benchmark { apply(benchmark, to: &event) }
      recorder.log.append(event)
      log.notice("Transcript request finished: \(outcome, privacy: .public)")
    }

    /// Run G: the loaded file through the feed alone, from its start, logged as one `feed` line.
    private static func measureFeedOnly(fileAt url: URL) async {
      let recorder = AdSkipMeasurement.Recorder(
        log: .standard(), mode: mode,
        readDevice: { await AdSkipMeasurement.DeviceReading.current() })
      let before = await recorder.readDevice()
      let startMeter = ProcessMeter.read()
      let started = ContinuousClock.now
      var outcome = "ok"
      var counters: TranscriptBenchmark.Counters?
      do {
        counters = try await TranscriptBenchmark.feedOnly(fileAt: url, from: 0)
      } catch {
        outcome = error is CancellationError ? "cancelled" : "failed"
      }
      let end = ProcessMeter.read()
      let audioSeconds = try? await SpeechAudioFeed.duration(ofFileAt: url)
      var event = recorder.event(
        kind: "feed", outcome: outcome, detail: AdSkipMeasurement.Detail(audioSeconds: audioSeconds),
        wall: TranscriptBenchmark.seconds(ContinuousClock.now - started),
        cpu: end.cpuSeconds - startMeter.cpuSeconds, meter: end, before: before,
        after: await recorder.readDevice())
      event.thermalStateBefore = before.thermalState
      if let counters { apply(counters, to: &event) }
      recorder.log.append(event)
      log.notice("Transcript feed run finished: \(outcome, privacy: .public)")
    }

    private static func apply(_ counters: TranscriptBenchmark.Counters, to event: inout AdSkipMeasurement.Event) {
      event.feedReads = counters.reads
      event.feedInputs = counters.inputs
      event.feedFrames = counters.frames
      event.feedReadSeconds = counters.readSeconds
      event.readySeconds = counters.readySeconds
      event.firstInputSeconds = counters.firstInputSeconds
      event.firstFinalSeconds = counters.firstFinalSeconds
      event.feedEndSeconds = counters.feedEndSeconds
      event.drainSeconds = counters.drainSeconds
      event.analyzerFormat = counters.target
      if counters.finals > 0 { event.finals = counters.finals }
      if let stalls = counters.stalls { event.stalls = stalls }
      if let maxLead = counters.maxLeadSeconds { event.maxLeadSeconds = maxLead }
    }

    /// The last status seen, for the sampler.
    private final class LatestStatus: @unchecked Sendable {
      var status: EpisodeTranscriptStatus?
    }

    /// Forwards everything to the player's real source and reports each downloaded episode the
    /// player loads.
    nonisolated struct LoadedFileObserver: PlaybackSkipRangeSource {
      let base: any PlaybackSkipRangeSource
      let loaded: @Sendable (URL) -> Void

      var isReadyForSkipRanges: Bool { get async { await base.isReadyForSkipRanges } }

      func skipRanges(for request: PlaybackSkipRangeRequest) async -> [PlayerSkipRange] {
        if request.episodeID != nil, request.fileURL.isFileURL { loaded(request.fileURL) }
        return await base.skipRanges(for: request)
      }

      func skipRangeChanges() -> AsyncStream<Void> {
        base.skipRangeChanges()
      }

      func undoSkip(_ range: PlayerSkipRange, for request: PlaybackSkipRangeRequest) async {
        await base.undoSkip(range, for: request)
      }

      func analysisStatus(for request: PlaybackSkipRangeRequest) async -> PlaybackAdAnalysisStatus {
        await base.analysisStatus(for: request)
      }

      func analysisStatusChanges() -> AsyncStream<Void> {
        base.analysisStatusChanges()
      }

      func checkNow(for request: PlaybackSkipRangeRequest) async {
        await base.checkNow(for: request)
      }
    }
  }
#endif
