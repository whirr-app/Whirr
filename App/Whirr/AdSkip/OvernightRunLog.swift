import AppModel
import Foundation
import Synchronization
import UIKit

/// One overnight processing run: durations, counts,
/// enums and dates only, never an episode, show, file name, path or text.
nonisolated struct OvernightRunRecord: Codable, Equatable, Sendable {
  enum End: String, Codable, Sendable {
    /// The pass returned.
    case drained
    /// The expiration handler ended it.
    case expired
    /// The handler found the setting off or no coordinator.
    case refused
  }

  /// The phone's state at one end of the run: what decides whether iOS lets the task go on.
  struct Reading: Codable, Equatable, Sendable {
    var battery: Float
    var externalPower: Bool
    var thermal: String
    var lowPower: Bool
    var background: Bool
  }

  var night: String
  var isRetry: Bool
  var startedAt: Date
  var endedAt: Date?
  var end: End?
  var startReading: Reading
  var endReading: Reading?
  var deliverSeconds: Double?
  var refreshSeconds: Double?
  var analyseSeconds: Double?
  var transcribeSeconds: Double?
  var adSkipRemainingAtStart: Int?
  var adSkipRemainingAtEnd: Int?
  /// Why overnight transcription did not start, when it did not.
  var transcriptionSkip: String?
  /// How each round ended, in order.
  var transcriptionEndings: [String] = []
  /// Distinct episodes a filler session ran on.
  var episodesStarted = 0
  var episodesCompleted = 0
  var audioSeconds = 0.0
  /// User plus system CPU of this process over the run. Recognition partly runs out of process, so
  /// this undercounts the recogniser.
  var cpuSeconds: Double?
}

/// The last `capacity` run records as one JSON file under Application Support, excluded from
/// backup. Written synchronously, so an expiry's record is on disk before the process suspends.
/// Pulled with a `devicectl` copy, like the other logs.
nonisolated final class OvernightRunLog: Sendable {
  static let capacity = 60

  static let standard = OvernightRunLog(
    directory: AppEnvironment.applicationSupportDirectory()
      .appendingPathComponent("OvernightRuns", isDirectory: true))

  private let directory: URL
  private let lock = Mutex(())

  init(directory: URL) { self.directory = directory }

  private var fileURL: URL { directory.appendingPathComponent("runs.json") }

  func records() -> [OvernightRunRecord] {
    lock.withLock { _ in read() }
  }

  func append(_ record: OvernightRunRecord) {
    lock.withLock { _ in
      let records = Array((read() + [record]).suffix(Self.capacity))
      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .iso8601
      encoder.outputFormatting = .sortedKeys
      guard let data = try? encoder.encode(records) else { return }
      if FileManager.default.fileExists(atPath: directory.path) == false {
        try? DiagnosticsLocations.prepare(directory)
      }
      try? data.write(to: fileURL, options: .atomic)
    }
  }

  private func read() -> [OvernightRunRecord] {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard let data = try? Data(contentsOf: fileURL),
      let records = try? decoder.decode([OvernightRunRecord].self, from: data)
    else { return [] }
    return records
  }
}

/// One run's record while it lasts; written once, whichever of the drain and expiry ends it.
@MainActor
final class OvernightRunTrace {
  private(set) var record: OvernightRunRecord
  private let log: OvernightRunLog
  private let cpuAtStart = OvernightRunTrace.processCPUSeconds()
  private var isFinished = false

  init(log: OvernightRunLog = .standard, isRetry: Bool, now: Date = Date()) {
    self.log = log
    record = OvernightRunRecord(
      night: AdSkipBackgroundAnalysis.nightKey(for: now), isRetry: isRetry, startedAt: now,
      startReading: Self.reading())
  }

  func step(_ path: WritableKeyPath<OvernightRunRecord, Double?>, _ body: () async -> Void) async {
    let began = ContinuousClock.now
    await body()
    record[keyPath: path] = Self.seconds(ContinuousClock.now - began)
  }

  func adSkipRemaining(_ remaining: Int?, atStart: Bool) {
    if atStart { record.adSkipRemainingAtStart = remaining } else { record.adSkipRemainingAtEnd = remaining }
  }

  func transcription(_ outcome: OvernightTranscription.Outcome) {
    record.transcriptionSkip = outcome.skip?.rawValue
    record.episodesStarted = Set(outcome.reports.flatMap(\.started)).count
    for report in outcome.reports {
      record.transcriptionEndings.append("\(report.ending)")
      record.episodesCompleted += report.completed
      record.audioSeconds += report.audioSeconds
    }
  }

  func finish(_ end: OvernightRunRecord.End, now: Date = Date()) {
    guard isFinished == false else { return }
    isFinished = true
    record.end = end
    record.endedAt = now
    record.endReading = Self.reading()
    record.cpuSeconds = Self.processCPUSeconds() - cpuAtStart
    log.append(record)
  }

  static func reading() -> OvernightRunRecord.Reading {
    let snapshot = AdSkipAnalysisConditions.current()
    return OvernightRunRecord.Reading(
      battery: UIDevice.current.batteryLevel, externalPower: snapshot.isOnExternalPower,
      thermal: describe(snapshot.thermalState), lowPower: snapshot.isLowPowerModeEnabled,
      background: UIApplication.shared.applicationState == .background)
  }

  private static func describe(_ state: ProcessInfo.ThermalState) -> String {
    switch state {
    case .nominal: "nominal"
    case .fair: "fair"
    case .serious: "serious"
    case .critical: "critical"
    @unknown default: "unknown"
    }
  }

  private static func processCPUSeconds() -> Double {
    var usage = rusage()
    guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
    let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6
    let system = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
    return user + system
  }

  private static func seconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
  }
}
