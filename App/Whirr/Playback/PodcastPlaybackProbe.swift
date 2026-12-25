#if DEBUG || PERF_INVESTIGATION
  import AVFoundation
  import AdSkip
  import AppModel
  import Foundation
  import Persistence
  import PlayerCore

  /// A single joined break, with no interaction with playback history or the analysis queues.
  /// The snapshot is revalidated on every trial. Results contain no download identifiers.
  @MainActor
  enum PodcastPlaybackProbe {
    static func enabled(in environment: [String: String]) -> Bool {
      environment["WHIRR_PLAYBACK_PROBE"] == "1" && environment["WHIRR_UI_HARNESS"] != "1"
    }

    static let active = enabled(in: ProcessInfo.processInfo.environment)

    enum Mode: String, CaseIterable {
      case current, precise, composed
    }

    static func batchEnabled(in environment: [String: String]) -> Bool {
      enabled(in: environment) && environment["WHIRR_PLAYBACK_BATCH"] == "1"
    }

    static func order(round: Int) -> [Mode] {
      let modes = Mode.allCases
      let start = round % modes.count
      return Array(modes[start...] + modes[..<start])
    }

    struct Plan {
      let precise: Bool
      let liveSeek: Bool
      let map: PlayerTrimMap
      var focus: Double?

      init(focus: Double, cuts: [PlayerTrimMap.Cut]) {
        self.focus = focus
        precise = true
        liveSeek = false
        map = PlayerTrimMap(cuts: cuts)
      }

      init(mode: Mode, ad: PlayerTrimMap.Cut, pauses: [PlayerTrimMap.Cut], drift: Bool, checkFormat: Bool) {
        liveSeek = mode != .composed
        precise = (drift && !pauses.isEmpty) || (mode != .current && checkFormat)
        map = PlayerTrimMap(cuts: mode == .composed ? pauses + [ad] : pauses)
      }
    }

    struct Snapshot {
      let episode: AdSkipLocalEpisode
      let fingerprint: AdSkipFileFingerprint
      let ads: [PlayerTrimMap.Cut]
    }

    enum Failure: String, Error {
      case unavailable, changed, noPauses, invalidAudio, notReady, seekFailed, timedOut, audioSession, invalidEdit
    }

    /// Only fresh-pass, non-terminal breaks are comparable in the disposable player.
    static func breaks(_ ranges: [PlayerSkipRange]) -> [PlayerTrimMap.Cut] {
      let sorted = ranges.filter {
        $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.start < $0.end
      }.sorted { $0.start == $1.start ? $0.end < $1.end : $0.start < $1.start }
      var joined: [PlayerSkipRange] = []
      for range in sorted {
        if let last = joined.last, range.start - last.end <= PlaybackEdges.joinGapSeconds {
          guard range.start > last.start, range.end > last.end else { continue }
          joined[joined.count - 1] = PlayerSkipRange(start: last.start, end: range.end, endsItem: range.endsItem)
        } else {
          joined.append(range)
        }
      }
      return joined.filter { !$0.endsItem }.map { .init(start: $0.start, end: $0.end) }
    }

    static func downloads() async throws -> [Snapshot] {
      guard let db = DatabaseHardware.sharedIfAvailable(), AdSkipPreference.isEnabled() else {
        throw Failure.unavailable
      }
      let reader = AdSkipComposition.makeLocalEpisodeReader(database: db)
      var snapshots: [Snapshot] = []
      for episode in try await reader.localEpisodes() {
        try Task.checkCancellation()
        if let snapshot = try await snapshot(episode, db: db) { snapshots.append(snapshot) }
      }
      return snapshots
    }

    static func snapshot(_ episode: AdSkipLocalEpisode, db: AppDatabase, enabled: Bool = AdSkipPreference.isEnabled())
      async throws -> Snapshot?
    {
      let store = AdSkipEpisodeStore(database: db)
      guard enabled, let row = try await store.episode(for: episode.identity),
        let id = row.id, row.state == .analysed,
        let fingerprint = FileSystemAdSkipFingerprinting().fingerprint(ofFileAt: episode.fileURL),
        fingerprint == AdSkipFileFingerprint(byteSize: row.fileByteSize, modificationTime: row.fileModificationTime)
      else { return nil }
      let rows = try await store.ranges(forEpisodeId: id)
      let ads = breaks(
        rows.filter {
          $0.startTime.isFinite && $0.endTime.isFinite && $0.startTime >= 0 && $0.endTime > $0.startTime
            && AdSkipRules.servedRevisions.contains($0.rulesRevision)
        }.map {
          PlayerSkipRange(
            start: PlaybackEdges.start(atItemStartFor: $0.startTime), end: $0.endTime, endsItem: $0.endsItem)
        })
      return ads.isEmpty ? nil : Snapshot(episode: episode, fingerprint: fingerprint, ads: ads)
    }

    static func pauses(_ snapshot: Snapshot, strength: TrimStrength?, db: AppDatabase) async throws -> (
      [PlayerTrimMap.Cut], Bool
    ) {
      guard let strength else { return ([], false) }
      guard let row = try await PauseTrimEpisodeStore(database: db).episode(for: snapshot.episode.identity),
        row.detectorRevision == PauseDetector.revision, row.state != .failed,
        snapshot.fingerprint
          == AdSkipFileFingerprint(byteSize: row.fileByteSize, modificationTime: row.fileModificationTime),
        let data = row.runs, let runs = PauseRuns(encoded: data)
      else { throw Failure.noPauses }
      return (PauseTrimPlanner.map(for: runs, strength: strength).cuts, row.state == .misaligned)
    }

    @concurrent
    static func needsCheck(_ url: URL) async throws -> Bool {
      let file = try AVAudioFile(forReading: url)
      return AudioFilePauseAnalyser.needsAlignmentCheck(file.fileFormat.streamDescription.pointee.mFormatID)
    }
  }

  enum BoundaryPreview {
    case originalStart, originalEnd, saved
    case adjusted(startMS: Int, endMS: Int)

    static func preferred(_ ads: [PlayerTrimMap.Cut]) -> Int {
      ads.firstIndex { $0.start >= 5 } ?? ads.firstIndex { $0.start > 0 } ?? 0
    }

    func plan(for ad: PlayerTrimMap.Cut) throws -> PodcastPlaybackProbe.Plan {
      switch self {
      case .originalStart: return .init(focus: ad.start, cuts: [])
      case .originalEnd: return .init(focus: ad.end, cuts: [])
      case .saved: return .init(focus: ad.start, cuts: [ad])
      case .adjusted(let startMS, let endMS):
        let start = ad.start + Double(startMS) / 1000
        let end = ad.end + Double(endMS) / 1000
        guard start >= 0, end - start >= 0.001 else { throw PodcastPlaybackProbe.Failure.invalidEdit }
        return .init(focus: start, cuts: [.init(start: start, end: end)])
      }
    }
  }
#endif
