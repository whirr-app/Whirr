import AppModel
import Persistence

/// Composes sleep rewind for the runtime graph. The trace is account-scoped, so without an account
/// nothing is recorded; the setup and removal graphs keep `SleepRewindDependencies.inert`.
enum SleepRewindComposition {
  static func dependencies(database: AppDatabase, accountId: Int64?) -> SleepRewindDependencies {
    guard let accountId else { return .inert }
    return SleepRewindDependencies(
      traceStore: ListeningTraceStore(database: database, accountId: accountId),
      sleepData: HealthKitSleepDataReader(),
      preferences: UserDefaultsSleepRewindPreferences())
  }
}
