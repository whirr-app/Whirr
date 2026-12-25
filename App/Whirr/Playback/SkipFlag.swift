#if DEBUG || PERF_INVESTIGATION
  import AVFoundation
  import AppModel
  import CryptoKit
  import Foundation
  import PlayerCore

  /// One trace per real player item. Nothing is written until the listener taps.
  @MainActor final class SkipTrace {
    nonisolated struct Seek: Codable, Sendable {
      let id: UUID
      let at: Date
      let from: Double?
      let target: Double
      var success: Bool?
      var landed: Double?
      var completedAt: Date?
      var firstTick: Double?
      var tickAt: Date?
    }

    private(set) var seeks: [Seek] = []
    private var awaitingTick = false
    func begin(from: Double?, target: Double) -> UUID {
      awaitingTick = false
      let id = UUID()
      if seeks.count >= 12 { seeks.removeFirst() }
      seeks.append(Seek(id: id, at: Date(), from: from, target: target))
      return id
    }

    func finish(_ id: UUID, success: Bool, at position: Double?) {
      guard let i = seeks.firstIndex(where: { $0.id == id }) else { return }
      seeks[i].landed = position
      seeks[i].completedAt = Date()
      seeks[i].success = success
      if i == seeks.count - 1 { awaitingTick = success }
    }

    func tick(_ position: Double) {
      guard awaitingTick, position.isFinite else { return }
      awaitingTick = false
      let i = seeks.count - 1
      seeks[i].firstTick = position
      seeks[i].tickAt = Date()
    }

    /// A matching target is evidence, not proof of the intent behind a seek.
    func match(_ receipt: PlaybackSkipReceipt?) -> UUID? {
      guard let receipt, !receipt.range.endsItem else { return nil }
      return seeks.last { abs($0.target - receipt.range.end) < 0.001 }?.id
    }

    private static let timings = NSMapTable<AVAsset, NSString>.weakToStrongObjects()
    static func register(_ asset: AVAsset, timing: PlaybackTrimTiming) {
      timings.setObject(timing == .precise ? "precise" : "estimated", forKey: asset)
    }

    static func timing(_ handle: RealAudioPlayerItemHandle) -> String {
      guard handle.trim != nil else { return "default" }
      return (timings.object(forKey: handle.item.asset) as String?) ?? "unknown"
    }
  }

  extension RealAudioPlayerItemHandle {
    var sourceClock: Double? {
      let now = item.currentTime().seconds
      guard now.isFinite else { return nil }
      return trim?.sourceTime(forPlayed: now) ?? now
    }
  }

  nonisolated struct SkipFlag: Codable, Sendable {
    struct Range: Codable, Sendable {
      let start: Double
      let end: Double
      let endsItem: Bool
    }
    let at: Date
    let episodeKey: String
    let position: Double
    let clock: Double?
    let rate: Double
    let route: String
    let streaming: Bool
    let reduceAds: Bool
    let analysis: String
    let timing: String
    let trim: String
    let trimCuts: Int
    let breaks: [Range]
    let lastAutomaticSkip: Range?
    let matchingTargetSeek: UUID?
    let seeks: [SkipTrace.Seek]

    static func key(item: String, episode: String) -> String {
      SHA256.hash(data: Data("\(item.utf8.count):\(item)\(episode)".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    @MainActor static func capture(_ playback: PlaybackModel, item: String, episode: String) -> Self? {
      let hardware = PlaybackHardware.shared
      let state = hardware.player.state
      guard playback.isLoaded(itemID: item, episodeID: episode),
        let loaded = state.item, loaded.id == item, loaded.episodeID == episode,
        let handle = hardware.engine.flagItem
      else { return nil }
      let receipt = playback.lastSkip
      let trace = handle.skipTrace
      return Self(
        at: Date(), episodeKey: key(item: item, episode: episode), position: state.globalPosition,
        clock: handle.sourceClock, rate: state.rate,
        route: AVAudioSession.sharedInstance().currentRoute.outputs.first?.portType.rawValue ?? "unknown",
        streaming: playback.isStreamingSource, reduceAds: AdSkipPreference.isEnabled(),
        analysis: String(describing: playback.adAnalysisStatus), timing: SkipTrace.timing(handle),
        trim: String(describing: playback.trimStatus), trimCuts: handle.trim?.cuts.count ?? 0,
        breaks: (playback.adBreaks?.breaks ?? []).map { Range(start: $0.start, end: $0.end, endsItem: $0.endsItem) },
        lastAutomaticSkip: receipt.map { Range(start: $0.range.start, end: $0.range.end, endsItem: $0.range.endsItem) },
        matchingTargetSeek: trace.match(receipt), seeks: trace.seeks)
    }
  }

  actor SkipFlagStore {
    static let shared = SkipFlagStore()

    func record(_ flag: SkipFlag) throws {
      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .millisecondsSince1970
      try save(
        encoder.encode(flag),
        directory: URL.applicationSupportDirectory.appendingPathComponent("SkipFlags", isDirectory: true))
    }

    func save(_ data: Data, directory: URL, limit: Int = 50) throws {
      let fm = FileManager.default
      var folder = directory
      try fm.createDirectory(at: folder, withIntermediateDirectories: true)
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try folder.setResourceValues(values)
      let file = folder.appendingPathComponent("\(UUID().uuidString).json")
      try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      let prior = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])
        .filter { $0.pathExtension == "json" && $0.lastPathComponent != file.lastPathComponent }
        .map { ($0, try $0.resourceValues(forKeys: [.creationDateKey]).creationDate ?? .distantPast) }
        .sorted { $0.1 > $1.1 }
      for (url, _) in prior.dropFirst(max(0, limit - 1)) { try fm.removeItem(at: url) }
    }
  }
#endif
