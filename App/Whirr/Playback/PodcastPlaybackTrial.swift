#if DEBUG || PERF_INVESTIGATION
  @preconcurrency import AVFoundation
  import AppModel
  import Foundation
  import Persistence
  import PlayerCore

  /// One run owns one disposable player. Clock progress is a proxy, never a claim about sound
  /// leaving the speaker. The view retains at most one source between runs.
  @MainActor
  final class PodcastPlaybackTrial {
    typealias Probe = PodcastPlaybackProbe
    typealias Failure = Probe.Failure

    struct Source {
      let episode: AdSkipLocalEpisode
      let fingerprint: AdSkipFileFingerprint
      let precise: Bool
      let asset: AVURLAsset
    }

    nonisolated struct Report: Encodable, Sendable {
      let id = UUID()
      let at = Date()
      let comparison: UUID
      var cpuMS = 0.0
      var footprintMB = 0.0
      var processPeakMB = 0.0
      let mode: String
      let trim: String
      let rate: Float
      var startupOnly = false
      var outcome = "running"
      var reused = false
      var precise = false
      var exempt = false
      var cuts = 0
      var ms: [String: Double] = [:]
      var thermal = ProcessInfo.processInfo.thermalState.rawValue
      var route = "unknown"
    }

    let snapshot: Probe.Snapshot
    let ad: PlayerTrimMap.Cut
    let mode: Probe.Mode
    let strength: TrimStrength?
    private(set) var report: Report
    private(set) var source: Source?
    var preview: BoundaryPreview?
    var onBoundary: (() -> Void)?
    private let started = ContinuousClock.now
    private let player = AVPlayer()
    private var boundary: Any?
    private var stopped = false
    private var crossed = false
    private var landed = false
    private var failedSeek = false

    init(
      snapshot: Probe.Snapshot, ad: PlayerTrimMap.Cut, mode: Probe.Mode, strength: TrimStrength?, rate: Float,
      comparison: UUID = UUID()
    ) {
      self.snapshot = snapshot
      self.ad = ad
      self.mode = mode
      self.strength = strength
      report = Report(comparison: comparison, mode: mode.rawValue, trim: strength?.rawValue ?? "off", rate: rate)
      report.route = AVAudioSession.sharedInstance().currentRoute.outputs.first?.portType.rawValue ?? "unknown"
    }

    private func mark(_ event: String) {
      let elapsed = (ContinuousClock.now - started).components
      report.ms[event] = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
    }

    func stop() {
      stopped = true
      if let boundary { player.removeTimeObserver(boundary) }
      boundary = nil
      player.pause()
      player.currentItem?.cancelPendingSeeks()
      player.replaceCurrentItem(with: nil)
    }

    func run(
      reusing retained: Source?, database: AppDatabase? = DatabaseHardware.sharedIfAvailable(),
      enabled: Bool = AdSkipPreference.isEnabled(), muted: Bool = false, startupOnly: Bool = false,
      session: AudioSessionConfigurator? = nil
    ) async -> Report {
      let before = ProcessMeter.read()
      report.startupOnly = startupOnly
      player.isMuted = muted || startupOnly
      var activeSession: AudioSessionConfigurator?
      do {
        try check()
        guard let database else { throw Failure.unavailable }
        let plan = try await resolvePlan(database, enabled: enabled)
        let asset = try await prepare(plan, reusing: retained)
        try check()
        if !player.isMuted {
          let audio =
            session
            ?? AudioSessionConfigurator(
              session: RealAudioSessionControlling(), work: BackgroundAudioSessionWork())
          let outcome = await withCheckedContinuation { continuation in
            audio.activateForPlayback { continuation.resume(returning: $0) }
          }
          if outcome.activateError == nil { activeSession = audio }
          guard outcome.configureError == nil, outcome.activateError == nil else { throw Failure.audioSession }
          mark("sessionReady")
          report.route = AVAudioSession.sharedInstance().currentRoute.outputs.first?.portType.rawValue ?? "unknown"
          try check()
        }
        try await play(asset, plan: plan)
        report.outcome = "complete"
      } catch {
        report.outcome = stopped || Task.isCancelled ? "cancelled" : (error as? Failure)?.rawValue ?? "failed"
      }
      mark("finish")
      let after = ProcessMeter.read()
      report.cpuMS = 1000 * (after.cpuSeconds - before.cpuSeconds)
      report.footprintMB = after.footprintMB
      report.processPeakMB = after.peakFootprintMB
      stop()
      if let activeSession {
        await withCheckedContinuation { continuation in
          activeSession.deactivate { _ in continuation.resume() }
        }
      }
      return report
    }

    private func check() throws {
      try Task.checkCancellation()
      if stopped { throw CancellationError() }
      if ContinuousClock.now - started > .seconds(30) { throw Failure.timedOut }
    }

    private func resolvePlan(_ db: AppDatabase, enabled: Bool) async throws -> Probe.Plan {
      guard let fresh = try await Probe.snapshot(snapshot.episode, db: db, enabled: enabled),
        fresh.fingerprint == snapshot.fingerprint, fresh.ads == snapshot.ads, fresh.ads.contains(ad)
      else { throw Failure.changed }
      mark("ranges")
      if let preview { return try preview.plan(for: ad) }
      let (pauses, drift) = try await Probe.pauses(snapshot, strength: strength, db: db)
      mark("pauses")
      let checkFormat = try await Probe.needsCheck(snapshot.episode.fileURL)
      report.exempt = !checkFormat
      mark("format")
      try check()
      return Probe.Plan(mode: mode, ad: ad, pauses: pauses, drift: drift, checkFormat: checkFormat)
    }

    private func prepare(_ plan: Probe.Plan, reusing retained: Source?) async throws -> AVAsset {
      let episode = snapshot.episode
      let url = episode.fileURL
      let asset: AVURLAsset
      mark("sourceStart")
      report.precise = plan.precise
      report.cuts = plan.map.cuts.count
      if let retained, retained.episode.identity == episode.identity, retained.episode.fileURL == url,
        retained.fingerprint == snapshot.fingerprint, retained.precise == plan.precise
      {
        asset = retained.asset
        report.reused = true
      } else {
        asset = AVURLAsset(
          url: url,
          options: CompositionTrimPreparer.sourceOptions(forFileURL: url, timing: plan.precise ? .precise : .estimated))
      }
      guard try await asset.loadTracks(withMediaType: .audio).first != nil,
        try await asset.load(.duration).seconds > ad.end
      else { throw Failure.invalidAudio }
      if preview != nil, let cut = plan.map.cuts.first {
        guard try await asset.load(.duration).seconds > cut.end else { throw Failure.invalidEdit }
      }
      mark("sourceReady")
      try check()
      source = Source(episode: episode, fingerprint: snapshot.fingerprint, precise: plan.precise, asset: asset)
      guard !plan.map.isEmpty else { return asset }
      guard let result = await CompositionTrimPreparer.buildComposition(map: plan.map, source: asset) else {
        throw Failure.invalidAudio
      }
      return result
    }

    private func play(_ asset: AVAsset, plan: Probe.Plan) async throws {
      guard FileSystemAdSkipFingerprinting().fingerprint(ofFileAt: snapshot.episode.fileURL) == snapshot.fingerprint
      else { throw Failure.changed }
      mark("prepared")
      let item = AVPlayerItem(asset: asset)
      player.replaceCurrentItem(with: item)
      while item.status == .unknown { try await wait() }
      guard item.status == .readyToPlay else { throw Failure.notReady }
      mark("itemReady")
      let seam = plan.focus ?? plan.map.playedTime(forSource: ad.start)
      let start = max(0, seam - 5)
      let end = plan.focus ?? plan.map.playedTime(forSource: ad.end)
      guard await player.seek(to: time(start), toleranceBefore: .zero, toleranceAfter: .zero) else {
        throw Failure.seekFailed
      }
      try check()
      mark("positioned")
      // A boundary observer at zero may never fire. A pre-roll uses the first moving clock.
      if !report.startupOnly && seam > start {
        boundary = player.addBoundaryTimeObserver(forTimes: [NSValue(time: time(seam))], queue: .main) { [weak self] in
          MainActor.assumeIsolated { self?.cross(live: plan.liveSeek, end: end) }
        }
      }
      player.playImmediately(atRate: report.rate)
      while player.currentTime().seconds <= start + 0.005 { try await wait() }
      mark("clockMoving")
      if report.startupOnly { return }
      if seam == start { cross(live: plan.liveSeek, end: end) }
      try await monitor(item, seam: seam, end: end)
    }

    private func monitor(_ item: AVPlayerItem, seam: Double, end: Double) async throws {
      while !landed || player.currentTime().seconds < end + 5 {
        if landed, report.ms["programmeClock"] == nil, player.currentTime().seconds > end + 0.005 {
          mark("programmeClock")
        }
        if failedSeek { throw Failure.seekFailed }
        if item.status == .failed { throw Failure.notReady }
        if player.currentTime().seconds >= item.duration.seconds - 0.01 { break }
        try check()
        // Use the same sampling interval on both sides of a live or composed join.
        let nearJoin = report.ms["programmeClock"] == nil && (crossed || player.currentTime().seconds >= seam - 0.2)
        try await Task.sleep(for: nearJoin ? .milliseconds(5) : .milliseconds(40))
      }
      guard landed else { throw Failure.seekFailed }
    }

    private func wait() async throws {
      try check()
      if player.currentItem?.status == .failed { throw Failure.notReady }
      try await Task.sleep(for: .milliseconds(5))
    }

    private func time(_ seconds: Double) -> CMTime {
      CMTime(seconds: seconds, preferredTimescale: PlayerTrimMap.timescale)
    }

    private func cross(live: Bool, end: Double) {
      guard !crossed, !stopped else { return }
      crossed = true
      mark("boundary")
      onBoundary?()
      guard live else {
        landed = true
        return
      }
      player.seek(to: time(end), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] ok in
        Task { @MainActor [weak self] in
          guard let self, !self.stopped else { return }
          self.mark("seekCompletion")
          self.failedSeek = !ok
          self.landed = ok
        }
      }
    }
  }
#endif
