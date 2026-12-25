import Foundation
import Persistence
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

/// `ListeningStatsModel` publishes the cached snapshot first, then refreshes; a failed
/// refresh keeps what it had and sets `isStale`, as `ItemHistoryModel` does.
@Suite struct ListeningStatsModelTests {

  @MainActor
  @Test("the cached snapshot is summarised before the refresh finishes")
  func cachedFirst() async {
    let provider = FakeProvider()
    provider.cached = ListeningStatsSummaryTests.snapshot(days: ["2026-11-05": 420])
    provider.refreshResult = true
    let model = Self.model(provider)

    await model.refresh(trigger: .appearance)

    #expect(model.summary?.todaySeconds == 420)
    #expect(model.isStale == false)
    #expect(provider.triggers == [.appearance])
  }

  @MainActor
  @Test("a successful refresh republishes the newly stored snapshot")
  func refreshRepublishes() async {
    let provider = FakeProvider()
    provider.cached = ListeningStatsSummaryTests.snapshot(days: ["2026-11-05": 60])
    provider.refreshResult = true
    provider.onRefresh = { provider.cached = ListeningStatsSummaryTests.snapshot(days: ["2026-11-05": 600]) }
    let model = Self.model(provider)

    await model.refresh(trigger: .explicit)

    #expect(model.summary?.todaySeconds == 600)
  }

  @MainActor
  @Test("a failed refresh keeps the cached figures and marks them stale")
  func failureIsStale() async {
    let provider = FakeProvider()
    provider.cached = ListeningStatsSummaryTests.snapshot(days: ["2026-11-05": 60])
    provider.refreshResult = false
    let model = Self.model(provider)

    await model.refresh(trigger: .explicit)

    #expect(model.summary?.todaySeconds == 60)
    #expect(model.isStale)
  }

  @MainActor
  @Test("with no snapshot and a failed refresh there is nothing to show")
  func nothingToShow() async {
    let provider = FakeProvider()
    provider.refreshResult = false
    let model = Self.model(provider)

    await model.refresh(trigger: .appearance)

    #expect(model.summary == nil)
  }

  @MainActor
  @Test("the upload drain is handed to the provider as its before-fetch step")
  func drainIsPassedThrough() async {
    let provider = FakeProvider()
    provider.refreshResult = true
    let drained = DrainFlag()
    let model = ListeningStatsModel(
      stats: provider, uploadDrain: { await drained.set() },
      now: { ListeningStatsSummaryTests.date(2026, 11, 5, hour: 12) },
      calendar: ListeningStatsSummaryTests.calendar)

    await model.refresh(trigger: .explicit)

    #expect(await drained.value)
  }

  // MARK: - Republish, native changes and Clear

  @MainActor
  @Test("a provider with no server refreshes without an error")
  func noServerRefreshIsNotStale() async {
    let provider = MergedListeningStatsProvider(
      server: nil, ledger: NoOpNativeListeningLedgerStore())
    let model = ListeningStatsModel(
      stats: provider, now: { ListeningStatsSummaryTests.date(2026, 11, 5, hour: 12) },
      calendar: ListeningStatsSummaryTests.calendar)

    await model.refresh(trigger: .explicit)

    #expect(model.isStale == false)
    #expect(model.summary == nil)
    #expect(model.statsRevision == 1)
  }

  @MainActor
  @Test("a provider that now has nothing empties the summary")
  func nilCacheEmptiesTheSummary() async {
    let provider = FakeProvider()
    provider.cached = ListeningStatsSummaryTests.snapshot(days: ["2026-11-05": 420])
    let model = Self.model(provider)
    await model.republish()
    #expect(model.summary != nil)

    provider.cached = nil
    await model.republish()

    #expect(model.summary == nil)
  }

  @MainActor
  @Test("republishing re-reads the cache without asking for a refresh")
  func republishReadsWithoutRefreshing() async {
    let provider = FakeProvider()
    provider.cached = ListeningStatsSummaryTests.snapshot(days: ["2026-11-05": 60])
    let model = Self.model(provider)

    await model.republish()

    #expect(model.summary?.todaySeconds == 60)
    #expect(provider.triggers.isEmpty)
    #expect(model.statsRevision == 0, "a republish is not a server fetch")
  }

  @MainActor
  @Test("the revision advances on a successful refresh only")
  func revisionFollowsSuccessfulRefreshes() async {
    let provider = FakeProvider()
    let model = Self.model(provider)

    provider.refreshResult = false
    await model.refresh(trigger: .explicit)
    #expect(model.statsRevision == 0)

    provider.refreshResult = true
    await model.refresh(trigger: .explicit)
    #expect(model.statsRevision == 1)
  }

  @MainActor
  @Test("clearing native listening clears the provider, republishes and advances the revision")
  func clearRepublishes() async {
    let provider = FakeProvider()
    provider.cached = ListeningStatsSummaryTests.snapshot(days: ["2026-11-05": 60])
    provider.onClear = { provider.cached = nil }
    let model = Self.model(provider)
    await model.republish()

    #expect(await model.clearNativeListeningHistory())

    #expect(provider.clears == 1)
    #expect(model.summary == nil)
    #expect(model.statsRevision == 1)
    #expect(provider.triggers.isEmpty, "Clear never refreshes the server figures")
  }

  @MainActor
  @Test("a restored listening history republishes and advances the revision without a refresh")
  func restoredListeningRepublishes() async {
    let provider = FakeProvider()
    let model = Self.model(provider)
    provider.cached = ListeningStatsSummaryTests.snapshot(days: ["2026-11-05": 90])

    await model.nativeListeningRestored()

    #expect(model.summary?.todaySeconds == 90)
    #expect(model.statsRevision == 1, "the widget re-reads on the revision")
    #expect(provider.triggers.isEmpty)
  }

  @MainActor
  @Test("a failed clear leaves the figures and the revision")
  func failedClear() async {
    let provider = FakeProvider()
    provider.cached = ListeningStatsSummaryTests.snapshot(days: ["2026-11-05": 60])
    provider.clearFails = true
    let model = Self.model(provider)
    await model.republish()

    #expect(await model.clearNativeListeningHistory() == false)

    #expect(model.summary?.todaySeconds == 60)
    #expect(model.statsRevision == 0)
  }

  @MainActor
  @Test("native changes republish at once, then at most once a minute, catching up when it ends")
  func nativeChangesAreThrottled() async {
    let provider = FakeProvider()
    provider.cached = ListeningStatsSummaryTests.snapshot(days: ["2026-11-05": 60])
    let clock = ManualClock(ListeningStatsSummaryTests.date(2026, 11, 5, hour: 12))
    let sleeper = Sleeper()
    let model = ListeningStatsModel(
      stats: provider, now: { clock.now }, calendar: ListeningStatsSummaryTests.calendar,
      sleep: { try await sleeper.sleep($0) })
    let observer = Task { await model.observeNativeChanges() }
    defer { observer.cancel() }

    provider.yieldChange()
    #expect(await waitUntil("first change published") { model.summary?.todaySeconds == 60 })
    let readsAfterFirst = provider.reads

    clock.advance(by: 10)
    provider.cached = ListeningStatsSummaryTests.snapshot(days: ["2026-11-05": 120])
    provider.yieldChange()
    #expect(await waitUntil("catch-up scheduled") { await sleeper.requested == [50] })
    clock.advance(by: 10)
    provider.yieldChange()
    await awaitQuiescence("third change handled") { "\(await sleeper.requested) \(provider.reads)" }
    #expect(await sleeper.requested == [50], "one catch-up per interval")
    #expect(provider.reads == readsAfterFirst, "nothing re-read inside the interval")
    #expect(model.summary?.todaySeconds == 60)

    clock.advance(by: 40)
    await sleeper.release()
    #expect(await waitUntil("catch-up published") { model.summary?.todaySeconds == 120 })

    clock.advance(by: 61)
    provider.cached = ListeningStatsSummaryTests.snapshot(days: ["2026-11-05": 180])
    provider.yieldChange()
    #expect(await waitUntil("next interval publishes at once") { model.summary?.todaySeconds == 180 })
    #expect(await sleeper.requested == [50])
  }

  /// Podcasts-only has no server, so the merged snapshot is stamped with the time it was read.
  /// Home's card re-ran the page for each of those stamps while it scrolled.
  @MainActor
  @Test("re-reading unchanged native-only figures leaves the summary's observers alone")
  func unchangedNativeOnlyRepublishDoesNotInvalidate() async {
    let clock = ManualClock(ListeningStatsSummaryTests.date(2026, 11, 5, hour: 12))
    let native = NativeListeningTotals(
      days: [.init(dayKey: "2026-11-05", seconds: 420)],
      shows: [.init(feedFingerprint: "feed", title: "Show", author: nil, seconds: 420)],
      weekdaySeconds: [5: 420], totalSeconds: 420, lastCreditedAt: nil)
    let provider = MergedListeningStatsProvider(
      server: nil, ledger: FixedLedger(totals: native),
      calendar: { ListeningStatsSummaryTests.calendar }, now: { clock.now })
    let model = ListeningStatsModel(
      stats: provider, now: { ListeningStatsSummaryTests.date(2026, 11, 5, hour: 12) },
      calendar: ListeningStatsSummaryTests.calendar)
    await model.republish()
    #expect(model.summary?.todaySeconds == 420)
    let invalidations = InvalidationCounter()
    withObservationTracking {
      _ = model.summary
    } onChange: {
      invalidations.count += 1
    }

    clock.advance(by: 5)
    await model.refresh(trigger: .appearance)

    #expect(invalidations.count == 0, "the card redraws for figures equal to the ones it shows")
  }

  /// Home decides whether the section exists from `hasSummary`; new figures redraw only the card.
  @MainActor
  @Test("new figures leave presence observers alone; gaining or losing a snapshot does not")
  func presenceChangesOnlyAtTheEdges() async {
    let provider = FakeProvider()
    let model = Self.model(provider)
    #expect(model.hasSummary == false)
    let edges = InvalidationCounter()
    withObservationTracking {
      _ = model.hasSummary
    } onChange: {
      edges.count += 1
    }

    provider.cached = ListeningStatsSummaryTests.snapshot(days: ["2026-11-05": 60])
    await model.republish()
    #expect(model.hasSummary)
    #expect(edges.count == 1)

    let figures = InvalidationCounter()
    withObservationTracking {
      _ = model.hasSummary
    } onChange: {
      figures.count += 1
    }
    provider.cached = ListeningStatsSummaryTests.snapshot(days: ["2026-11-05": 600])
    await model.republish()
    #expect(model.summary?.todaySeconds == 600)
    #expect(figures.count == 0, "Home's page re-ran for new figures")

    provider.cached = nil
    await model.republish()
    #expect(model.hasSummary == false)
    #expect(figures.count == 1)
  }

  @MainActor
  private static func model(_ provider: FakeProvider) -> ListeningStatsModel {
    ListeningStatsModel(
      stats: provider, now: { ListeningStatsSummaryTests.date(2026, 11, 5, hour: 12) },
      calendar: ListeningStatsSummaryTests.calendar)
  }
}

private final class InvalidationCounter: @unchecked Sendable {
  var count = 0
}

private struct FixedLedger: NativeListeningLedgerStoring {
  let totals: NativeListeningTotals

  func credit(episodeRowID: Int64, seconds: Double, at date: Date, calendar: Calendar)
    async throws -> Bool
  { false }

  func totals(calendar: Calendar) async throws -> NativeListeningTotals { totals }
  func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
  func clear() async throws {}
}

private actor DrainFlag {
  private(set) var value = false
  func set() { value = true }
}

private final class FakeProvider: ListeningStatsProviding, @unchecked Sendable {
  private let lock = NSLock()
  private var _cached: ListeningStatsSnapshot?
  private var _triggers: [ListeningStatsRefreshTrigger] = []
  private var _reads = 0
  private var _clears = 0
  var refreshResult = false
  var clearFails = false
  var onRefresh: (@Sendable () -> Void)?
  var onClear: (@Sendable () -> Void)?
  private let changeStream: AsyncStream<Void>
  private let changeContinuation: AsyncStream<Void>.Continuation

  init() {
    (changeStream, changeContinuation) = AsyncStream.makeStream()
  }

  var cached: ListeningStatsSnapshot? {
    get { lock.withLock { _cached } }
    set { lock.withLock { _cached = newValue } }
  }

  var triggers: [ListeningStatsRefreshTrigger] { lock.withLock { _triggers } }
  var reads: Int { lock.withLock { _reads } }
  var clears: Int { lock.withLock { _clears } }

  func yieldChange() { changeContinuation.yield() }

  func cachedListeningStats() async -> ListeningStatsSnapshot? {
    lock.withLock {
      _reads += 1
      return _cached
    }
  }

  func nativeListeningChanges() -> AsyncStream<Void> { changeStream }

  struct ClearFailed: Error {}

  func clearNativeListening() async throws {
    if clearFails { throw ClearFailed() }
    lock.withLock { _clears += 1 }
    onClear?()
  }

  func refreshListeningStats(
    trigger: ListeningStatsRefreshTrigger, beforeFetch: @escaping @Sendable () async -> Void
  ) async -> Bool {
    lock.withLock { _triggers.append(trigger) }
    await beforeFetch()
    onRefresh?()
    return refreshResult
  }
}

private final class ManualClock: @unchecked Sendable {
  private let lock = NSLock()
  private var current: Date
  init(_ start: Date) { current = start }
  var now: Date { lock.withLock { current } }
  func advance(by seconds: TimeInterval) { lock.withLock { current += seconds } }
}

/// Records each requested delay and parks the sleeper on a held gate until released.
private actor Sleeper {
  private(set) var requested: [TimeInterval] = []
  private let gate: TestGate<Void> = {
    let gate = TestGate<Void>(label: "native republish sleep")
    gate.hold()
    return gate
  }()

  func sleep(_ seconds: TimeInterval) async throws {
    requested.append(seconds)
    await gate.pass()
  }

  func release() {
    gate.release()
  }
}
