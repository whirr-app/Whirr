import Foundation
import Observation
import Persistence

/// What the shell's download indicator shows. Only queued and downloading entries count: paused,
/// interrupted, failed and Wi-Fi-waiting ones can sit for days, and a ring they held up would stop
/// meaning anything. Downloads lists them all.
public struct DownloadActivitySummary: Sendable, Equatable {
  public let bookCount: Int
  public let episodeCount: Int
  /// Mean progress across the active entries, floored to a whole percent, so the ring redraws at
  /// most a hundred times per download rather than once per progress write.
  public let percent: Int

  public init(bookCount: Int, episodeCount: Int, percent: Int) {
    self.bookCount = bookCount
    self.episodeCount = episodeCount
    self.percent = percent
  }

  public var activeCount: Int { bookCount + episodeCount }
  public var fraction: Double { Double(percent) / 100 }

  /// `nil` when nothing is queued or downloading.
  public static func make(from entries: some Sequence<DownloadActivityEntry>) -> Self? {
    var books = 0
    var episodes = 0
    var progressTotal = 0.0
    for entry in entries {
      switch entry.status {
      case .downloading(let fraction): progressTotal += min(max(fraction, 0), 1)
      case .queued: break
      case .notDownloaded, .waitingForWiFi, .paused, .pausedAuth, .interrupted, .deleting, .failed,
        .completed:
        continue
      }
      switch entry.kind {
      case .audiobook: books += 1
      case .episode: episodes += 1
      }
    }
    let count = books + episodes
    guard count > 0 else { return nil }
    let percent = Int((progressTotal / Double(count) * 100).rounded(.down))
    return Self(bookCount: books, episodeCount: episodes, percent: percent)
  }
}

/// One row of the Downloads screen's Downloading section.
public struct DownloadActivityRow: Sendable, Equatable, Identifiable {
  public let entry: DownloadActivityEntry
  /// The exact sampled count while Downloads is open, else the observation's 1% step.
  public let receivedBytes: Int64
  /// `nil` until three seconds of samples, and whenever the entry is not downloading.
  public let bytesPerSecond: Double?
  /// `nil` without a speed, without a total, or once a feed's declared length is passed.
  public let secondsRemaining: TimeInterval?

  public init(
    entry: DownloadActivityEntry, receivedBytes: Int64, bytesPerSecond: Double?,
    secondsRemaining: TimeInterval?
  ) {
    self.entry = entry
    self.receivedBytes = receivedBytes
    self.bytesPerSecond = bytesPerSecond
    self.secondsRemaining = secondsRemaining
  }

  public var id: String { entry.id }

  /// `nil` while the total is unknown, for an indeterminate bar.
  public var progressFraction: Double? {
    guard let expected = entry.expectedBytes, expected > 0 else { return nil }
    return min(max(Double(receivedBytes) / Double(expected), 0), 1)
  }
}

/// Monotonic time and the pause between samples, injectable so tests drive the rate.
public protocol DownloadActivityClock: Sendable {
  /// Seconds on a clock that never goes backwards.
  func now() -> TimeInterval
  /// Throws when the sampling task is cancelled, which ends the loop.
  func sleep(seconds: TimeInterval) async throws
}

public struct SystemDownloadActivityClock: DownloadActivityClock {
  private let origin = ContinuousClock.now

  public init() {}

  public func now() -> TimeInterval {
    let elapsed = ContinuousClock.now - origin
    return TimeInterval(elapsed.components.seconds)
      + TimeInterval(elapsed.components.attoseconds) / 1e18
  }

  public func sleep(seconds: TimeInterval) async throws {
    try await Task.sleep(for: .seconds(seconds))
  }
}

/// The shell's one view of downloads in flight, across books and both kinds of episode. The bar's
/// indicator reads `isActive` and `summary`; the Downloads screen reads `rows`. Each is published
/// only on change, so progress redraws the ring or the rows and never the shell.
///
/// Speed comes from sampling exact byte counts once a second, which runs only while a Downloads
/// screen has asked for it (`beginSampling`); the indicator alone never wakes a timer.
@MainActor
@Observable
public final class DownloadActivityModel {
  public private(set) var isActive = false
  public private(set) var summary: DownloadActivitySummary?
  public private(set) var rows: [DownloadActivityRow] = []

  @ObservationIgnored private let reading: any DownloadActivityReading
  @ObservationIgnored private let clock: any DownloadActivityClock
  @ObservationIgnored private var observed: [DownloadActivityEntry] = []
  @ObservationIgnored private var exactBytes: [String: Int64] = [:]
  @ObservationIgnored private var estimators: [String: DownloadRateEstimator] = [:]
  @ObservationIgnored private var samplingDemand = 0
  @ObservationIgnored private var samplingTask: Task<Void, Never>?
  @ObservationIgnored private var observationTask: Task<Void, Never>?

  public init(
    reading: any DownloadActivityReading,
    clock: any DownloadActivityClock = SystemDownloadActivityClock()
  ) {
    self.reading = reading
    self.clock = clock
    // Subscribed synchronously so the first emission cannot be missed.
    let stream = reading.observeDownloadActivity()
    observationTask = Task { [weak self] in
      for await entries in stream {
        self?.apply(entries)
      }
    }
  }

  deinit {
    observationTask?.cancel()
    samplingTask?.cancel()
  }

  /// The combined speed of everything moving, for the section header.
  public var totalBytesPerSecond: Double? {
    let rates = rows.compactMap(\.bytesPerSecond)
    return rates.isEmpty ? nil : rates.reduce(0, +)
  }

  /// A Downloads screen appeared. Calls nest: sampling runs until every screen has ended it.
  public func beginSampling() {
    samplingDemand += 1
    guard samplingTask == nil else { return }
    samplingTask = Task { [weak self, clock] in
      while !Task.isCancelled {
        await self?.sample()
        do { try await clock.sleep(seconds: 1) } catch { return }
      }
    }
  }

  public func endSampling() {
    samplingDemand = max(samplingDemand - 1, 0)
    guard samplingDemand == 0 else { return }
    samplingTask?.cancel()
    samplingTask = nil
    exactBytes = [:]
    estimators = [:]
    publish()
  }

  var isSampling: Bool { samplingTask != nil }

  /// One exact read. A rate is kept only for entries the read finds downloading, so a pause or a
  /// finish drops it and a resume warms up again.
  func sample() async {
    // A read that ends after `endSampling` must not bring back the rates it dropped.
    guard let entries = try? await reading.currentDownloadActivity(), !Task.isCancelled else {
      return
    }
    let now = clock.now()
    var nextExact: [String: Int64] = [:]
    var nextEstimators: [String: DownloadRateEstimator] = [:]
    for entry in entries {
      guard case .downloading = entry.status else { continue }
      var estimator = estimators[entry.id] ?? DownloadRateEstimator()
      estimator.record(bytes: entry.receivedBytes, at: now)
      nextEstimators[entry.id] = estimator
      nextExact[entry.id] = entry.receivedBytes
    }
    exactBytes = nextExact
    estimators = nextEstimators
    publish()
  }

  private func apply(_ entries: [DownloadActivityEntry]) {
    observed = entries
    publish()
  }

  private func publish() {
    let nextSummary = DownloadActivitySummary.make(from: observed)
    if summary != nextSummary { summary = nextSummary }
    if isActive != (nextSummary != nil) { isActive = nextSummary != nil }
    let nextRows = Self.ordered(observed).map { row(for: $0) }
    if rows != nextRows { rows = nextRows }
  }

  private func row(for entry: DownloadActivityEntry) -> DownloadActivityRow {
    let received = max(entry.receivedBytes, exactBytes[entry.id] ?? 0)
    guard case .downloading = entry.status,
      let rate = estimators[entry.id]?.bytesPerSecond
    else {
      return DownloadActivityRow(
        entry: entry, receivedBytes: received, bytesPerSecond: nil, secondsRemaining: nil)
    }
    var remaining: TimeInterval?
    if rate > 0, let expected = entry.expectedBytes, received < expected {
      remaining = Double(expected - received) / rate
    }
    return DownloadActivityRow(
      entry: entry, receivedBytes: received, bytesPerSecond: rate, secondsRemaining: remaining)
  }

  /// Downloading, then queued, then waiting for Wi-Fi, then everything stopped; title order within.
  private static func ordered(_ entries: [DownloadActivityEntry]) -> [DownloadActivityEntry] {
    entries.sorted { lhs, rhs in
      let (left, right) = (rank(lhs.status), rank(rhs.status))
      if left != right { return left < right }
      switch lhs.title.localizedStandardCompare(rhs.title) {
      case .orderedAscending: return true
      case .orderedDescending: return false
      case .orderedSame: return lhs.id < rhs.id
      }
    }
  }

  private static func rank(_ status: ItemDownloadStatus) -> Int {
    switch status {
    case .downloading: 0
    case .queued: 1
    case .waitingForWiFi: 2
    case .paused, .pausedAuth, .interrupted, .failed, .notDownloaded, .deleting, .completed: 3
    }
  }
}
