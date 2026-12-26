import AppModel
import Foundation
import PlayerCore
import SyncEngine
import TestSupport

/// The audio hardware: it plays when told to and reports only what a scenario lets it report.
@MainActor
final class SimulatedAudioEngine: AudioEngine {
  enum Command: Equatable {
    case load(isFile: Bool, place: Double)
    case play, pause
    case seek(Double)
    case stop
  }

  let events: AsyncStream<AudioEngineEvent>
  private let continuation: AsyncStream<AudioEngineEvent>.Continuation
  private var resources: [Int: URL] = [:]
  private var generation = 0
  private(set) var commands: [Command] = []
  private(set) var url: URL?
  private(set) var trackStart = 0.0
  private(set) var trackDuration = 0.0
  private(set) var offset = 0.0
  private(set) var isReady = false
  private(set) var isAskedToPlay = false
  /// Files the engine was told to open that were not on disk.
  private(set) var missingFiles: [String] = []

  var place: Double { trackStart + offset }
  var isPlayingFile: Bool { url?.isFileURL == true }
  var isAudible: Bool { url != nil && isReady && isAskedToPlay }

  init() { (events, continuation) = AsyncStream<AudioEngineEvent>.makeStream() }

  /// As the App's `StreamConfiguringPlaybackSyncing` does, before the matching load.
  func configure(_ prepared: PreparedPlayback) {
    resources = Dictionary(uniqueKeysWithValues: prepared.tracks.map { ($0.index, $0.url) })
  }

  func load(track: PlaybackTrack, localOffset: Double, rate: Double, generation: Int, trim: PlayerTrimMap?) {
    self.generation = generation
    url = resources[track.index]
    trackStart = track.startOffset ?? 0
    trackDuration = track.duration ?? 0
    offset = localOffset
    isReady = false
    isAskedToPlay = false
    commands.append(.load(isFile: isPlayingFile, place: place))
    if let url, url.isFileURL, FileManager.default.fileExists(atPath: url.path) == false {
      missingFiles.append(url.lastPathComponent)
    }
  }

  func play() {
    isAskedToPlay = true
    commands.append(.play)
  }
  func pause() {
    isAskedToPlay = false
    commands.append(.pause)
  }
  func seek(toLocalOffset offset: Double) {
    self.offset = offset
    isReady = false
    commands.append(.seek(trackStart + offset))
  }
  func stop() {
    url = nil
    isAskedToPlay = false
    commands.append(.stop)
  }
  func setRate(_ rate: Double) {}
  func setVolume(_ volume: Double) {}
  func setBoundary(atLocalOffset offset: Double?) {}

  func becomeReady() {
    isReady = true
    continuation.yield(.ready(generation: generation))
  }

  func runDry() {
    isReady = false
    continuation.yield(.buffering(generation: generation))
  }

  /// Plays on without crossing the end of the track, and returns the seconds heard.
  func advance(by seconds: Double) -> Double {
    let heard = min(seconds, trackDuration - offset)
    offset += heard
    continuation.yield(.positionUpdated(generation: generation, localOffset: offset))
    if offset >= trackDuration {
      isReady = false
      continuation.yield(.trackFinished(generation: generation))
    }
    return heard
  }
}

final class SimulatedPlaybackClock: PlaybackClock, SyncClock, Sendable {
  private let seconds = Locked(1_000.0)
  private let readings = Locked(0)

  func advance(by interval: Double) { seconds.withValue { $0 += interval } }
  func now() -> Double { seconds.value }
  /// Moves on a little at every reading, as a real clock does: the app tells what the server has
  /// not seen by comparing times, so no two reports may be saved at the same one. The player's own
  /// clock does not, since it checks its position against the time to a hundredth of a second.
  func now() -> Date {
    let reading = readings.withValue { count -> Int in
      count += 1
      return count
    }
    return Date(timeIntervalSince1970: 1_700_000_000 + seconds.value + Double(reading) / 1_000)
  }
}

@MainActor
final class SimulatedStallDeadline: PlayerStallScheduling {
  let timeouts: AsyncStream<Int>
  private let continuation: AsyncStream<Int>.Continuation
  private var pending: Int?

  init() { (timeouts, continuation) = AsyncStream<Int>.makeStream() }

  func schedule(after seconds: Double, token: Int) { pending = token }
  func cancel() { pending = nil }
  func expire() {
    if let pending { continuation.yield(pending) }
    pending = nil
  }
}

/// Never elapses, so no probe of a slow stream depends on the wall clock.
struct SimulatedBufferingClock: PlaybackBufferingClock {
  func sleep() async { do { try await Task.sleep(for: .seconds(3_600)) } catch {} }
}

/// Nothing rewinds on resume, so the listener's place is what the history says it is.
struct SimulatedPlaybackPreferences: PlaybackPreferences {
  func loadRate() -> Double? { nil }
  func saveRate(_ rate: Double) {}
  func loadSmartRewindEnabled() -> Bool { false }
  func loadSleepTimerResumeGraceSeconds() -> Double { 0 }
}
