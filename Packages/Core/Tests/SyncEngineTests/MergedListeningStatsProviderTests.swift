import Foundation
import Persistence
import TestSupport
import Testing

@testable import ABSApi
@testable import SyncEngine

/// `MergedListeningStatsProvider` reads the server snapshot with the ledger's totals and leaves
/// refreshing to the server provider.
@Suite struct MergedListeningStatsProviderTests {

  private static let now = Date(timeIntervalSince1970: 1_793_885_230)

  @Test func cachedMergesTheServerSnapshotWithTheLedger() async throws {
    let server = FakeServer(snapshot: Self.serverSnapshot)
    let provider = MergedListeningStatsProvider(
      server: server, ledger: FakeLedger(totals: Self.nativeTotals), now: { Self.now })

    let merged = try #require(await provider.cachedListeningStats())
    #expect(merged.totalSeconds == 700)
    #expect(merged.titles.map(\.id) == ["book", "native:fp"])
  }

  @Test func anUnreadableLedgerLeavesTheServerSnapshot() async throws {
    let provider = MergedListeningStatsProvider(
      server: FakeServer(snapshot: Self.serverSnapshot), ledger: FakeLedger(totals: nil),
      now: { Self.now })
    #expect(await provider.cachedListeningStats() == Self.serverSnapshot)
  }

  @Test func refreshForwardsTheTriggerTheFetchHookAndTheResult() async {
    let server = FakeServer(snapshot: nil, refreshResult: false)
    let provider = MergedListeningStatsProvider(server: server, ledger: FakeLedger(totals: .empty))
    let hook = HookCounter()

    #expect(await provider.refreshListeningStats(trigger: .appearance) { await hook.increment() } == false)

    #expect(server.triggers == [.appearance])
    #expect(await hook.value == 1, "the server provider ran the caller's beforeFetch")
  }

  /// The coordinator's appearance throttle reads its own stored row, so native listening that
  /// makes the merged snapshot non-nil cannot stand in for a server fetch.
  @Test func aNativeOnlySnapshotNeverSuppressesAServerFetch() async throws {
    let harness = try await CoordinatorHarness.make(now: Self.now)
    harness.http.enqueue(CoordinatorHarness.emptyResponse())
    let provider = MergedListeningStatsProvider(
      server: harness.coordinator, ledger: FakeLedger(totals: Self.nativeTotals), now: { Self.now })
    #expect(await provider.cachedListeningStats() != nil)

    #expect(await provider.refreshListeningStats(trigger: .appearance))

    #expect(harness.http.requests.map(\.url.path) == ["/api/me/listening-stats"])
  }

  @Test func aProviderWithNoServerRefreshesTheLedgerAndReportsSuccess() async throws {
    let provider = MergedListeningStatsProvider(
      server: nil, ledger: FakeLedger(totals: Self.nativeTotals), now: { Self.now })
    let hook = HookCounter()

    let succeeded = await provider.refreshListeningStats(trigger: .explicit) {
      await hook.increment()
    }

    #expect(succeeded, "the ledger is already the current figure")
    #expect(await hook.value == 0, "no request is made, so the before-fetch upload drain does not run")
    let cached = try #require(await provider.cachedListeningStats())
    #expect(cached.totalSeconds == 100)
    #expect(cached.titles.map(\.id) == ["native:fp"])
    #expect(cached.includesNativeListening)
  }

  @Test func aProviderWithNoServerAndAnEmptyLedgerHasNothingCached() async {
    let provider = MergedListeningStatsProvider(server: nil, ledger: FakeLedger(totals: .empty))
    #expect(await provider.cachedListeningStats() == nil)
  }

  @Test func nativeChangesForwardTheLedger() async {
    let provider = MergedListeningStatsProvider(
      server: NoOpListeningStatsProviding(), ledger: FakeLedger(totals: .empty, changeCount: 2))
    var count = 0
    for await _ in provider.nativeListeningChanges() { count += 1 }
    #expect(count == 2)
  }

  @Test func clearForwardsToTheLedgerAndLeavesTheServer() async throws {
    let ledger = FakeLedger(totals: .empty)
    let server = FakeServer(snapshot: Self.serverSnapshot)
    let provider = MergedListeningStatsProvider(server: server, ledger: ledger)

    try await provider.clearNativeListening()

    #expect(await ledger.clears.value == 1)
    #expect(server.triggers.isEmpty)
  }

  @Test func aProviderWithNoLedgerHasAFinishedChangeStream() async {
    var count = 0
    for await _ in NoOpListeningStatsProviding().nativeListeningChanges() { count += 1 }
    #expect(count == 0)
  }

  // MARK: - Fixtures

  private static let serverSnapshot = ListeningStatsSnapshot(
    fetchedAt: now - 60, totalSeconds: 600, days: [.init(date: "2026-11-05", seconds: 600)],
    weekdaySeconds: [5: 600], titles: [.init(serverItemId: "book", title: "Book", author: nil, seconds: 600)])

  private static let nativeTotals = NativeListeningTotals(
    days: [.init(dayKey: "2026-11-05", seconds: 100)],
    shows: [.init(feedFingerprint: "fp", title: "Show", author: nil, seconds: 100)],
    weekdaySeconds: [5: 100], totalSeconds: 100, lastCreditedAt: now - 30)

  private final class FakeServer: ListeningStatsProviding, @unchecked Sendable {
    private let lock = NSLock()
    private let snapshot: ListeningStatsSnapshot?
    private let refreshResult: Bool
    private var recorded: [ListeningStatsRefreshTrigger] = []

    init(snapshot: ListeningStatsSnapshot?, refreshResult: Bool = true) {
      self.snapshot = snapshot
      self.refreshResult = refreshResult
    }

    var triggers: [ListeningStatsRefreshTrigger] { lock.withLock { recorded } }

    func cachedListeningStats() async -> ListeningStatsSnapshot? { snapshot }

    func refreshListeningStats(
      trigger: ListeningStatsRefreshTrigger, beforeFetch: @escaping @Sendable () async -> Void
    ) async -> Bool {
      lock.withLock { recorded.append(trigger) }
      await beforeFetch()
      return refreshResult
    }
  }

  private struct FakeLedger: NativeListeningLedgerStoring {
    struct Unreadable: Error {}
    /// Nil makes `totals` throw.
    let totals: NativeListeningTotals?
    var changeCount = 0
    let clears = HookCounter()

    func credit(episodeRowID: Int64, seconds: Double, at date: Date, calendar: Calendar)
      async throws -> Bool
    { false }

    func totals(calendar: Calendar) async throws -> NativeListeningTotals {
      guard let totals else { throw Unreadable() }
      return totals
    }

    func changes() -> AsyncStream<Void> {
      let count = changeCount
      return AsyncStream { continuation in
        for _ in 0..<count { continuation.yield() }
        continuation.finish()
      }
    }

    func clear() async throws { await clears.increment() }
  }

  private actor HookCounter {
    private(set) var value = 0
    func increment() { value += 1 }
  }

  private struct CoordinatorHarness {
    let coordinator: ListeningStatsCoordinator
    let http: FakeHTTPClient

    static func make(now: Date) async throws -> CoordinatorHarness {
      let server = try ABSServerConfig(url: try #require(URL(string: "https://stats.example.test")))
      let clientUUID = UUID().uuidString
      let account = try TokenAccount(
        credentialNamespace: AccountRecord.credentialNamespace(forClientUUID: clientUUID), userID: "user_fixture")
      let tokenStore = InMemoryTokenStore()
      try tokenStore.save(TokenPair(accessToken: "canary-access", refreshToken: "canary-refresh"), for: account)
      let http = FakeHTTPClient()
      let client = ABSClient(server: server, httpClient: http, tokenStore: tokenStore)
      let database = try AppDatabase.inMemory()
      try await database.writeAsync { db in
        var record = AccountRecord(
          clientUUID: clientUUID, serverBaseURL: server.baseURL.absoluteString, serverUserId: "user_fixture",
          serverVersion: "2.35.1")
        try record.insert(db)
      }
      return CoordinatorHarness(
        coordinator: ListeningStatsCoordinator(client: client, database: database, now: { now }), http: http)
    }

    static func emptyResponse() -> HTTPResponse {
      let body: [String: Any] = [
        "totalTime": 0, "today": 0, "days": [String: Double](), "dayOfWeek": [String: Double](),
        "items": [String: Any](), "recentSessions": [Any](),
      ]
      return HTTPResponse(
        statusCode: 200, headers: ["Content-Type": "application/json"],
        body: try! JSONSerialization.data(withJSONObject: body))
    }
  }
}
