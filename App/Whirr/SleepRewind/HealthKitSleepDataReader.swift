import AppModel
import Foundation
import HealthKit

/// Reads sleep analysis from Health for sleep rewind, read-only. Intervals go straight back to the
/// caller for one resolve or one recent-sleep answer: nothing here stores, logs or traces them
/// (SECURITY.md rule 22).
nonisolated struct HealthKitSleepDataReader: SleepDataReading {
  private let store = HKHealthStore()
  private let sleepType = HKCategoryType(.sleepAnalysis)

  var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

  /// Any error, including a locked device's `errorDatabaseInaccessible` or a denial, reads as no
  /// sleep: the offer then waits for a later open.
  func sleepIntervals(in window: DateInterval) async -> [SleepInterval] {
    guard isAvailable else { return [] }
    let predicate = HKQuery.predicateForSamples(
      withStart: window.start, end: window.end, options: [])
    let descriptor = HKSampleQueryDescriptor(
      predicates: [.categorySample(type: sleepType, predicate: predicate)],
      sortDescriptors: [SortDescriptor(\.startDate)])
    guard let samples = try? await descriptor.result(for: store) else { return [] }
    return samples.compactMap(Self.interval(from:))
  }

  /// A foreground `HKObserverQuery` on sleep analysis: no background delivery, so it reports only
  /// while the app runs. It stops when the consumer stops listening, and an error, such
  /// as no authorization, finishes the stream.
  func sleepDataChanges() -> AsyncStream<Void> {
    guard isAvailable else { return AsyncStream { $0.finish() } }
    let (changes, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    let query = HKObserverQuery(sampleType: sleepType, predicate: nil) { _, completion, error in
      if error == nil { continuation.yield() } else { continuation.finish() }
      completion()
    }
    let running = RunningQuery(store: store, query: query)
    continuation.onTermination = { _ in running.stop() }
    store.execute(query)
    return changes
  }

  func requestAccess() async {
    guard isAvailable else { return }
    try? await store.requestAuthorization(toShare: [], read: [sleepType])
  }

  /// Carries the observer query to the stream's termination handler.
  private final class RunningQuery: @unchecked Sendable {
    private let store: HKHealthStore
    private let query: HKObserverQuery

    init(store: HKHealthStore, query: HKObserverQuery) {
      self.store = store
      self.query = query
    }

    func stop() { store.stop(query) }
  }

  static func interval(from sample: HKCategorySample) -> SleepInterval? {
    guard let kind = kind(of: sample.value) else { return nil }
    return SleepInterval(start: sample.startDate, end: sample.endDate, kind: kind)
  }

  /// Every asleep stage counts as asleep; an unknown future value is dropped rather than guessed.
  static func kind(of value: Int) -> SleepInterval.Kind? {
    switch HKCategoryValueSleepAnalysis(rawValue: value) {
    case .asleepUnspecified, .asleepCore, .asleepDeep, .asleepREM: .asleep
    case .awake: .awake
    case .inBed: .inBed
    default: nil
    }
  }
}
