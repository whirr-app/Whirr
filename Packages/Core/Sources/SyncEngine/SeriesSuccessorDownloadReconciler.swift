import Foundation
import Persistence

// MARK: - Boundaries

/// The store calls the reconciler makes. `SeriesSuccessorDownloadStore` is the production one.
public protocol SeriesSuccessorDownloadStoring: Sendable {
  /// The book the listener is far enough into to warrant downloading its successor, or nil.
  func currentBase() async throws -> String?
  func hasClaim(serverItemId: String) async throws -> Bool
  func recordClaim(serverItemId: String, base: String, at date: Date) async throws
}

extension SeriesSuccessorDownloadStore: SeriesSuccessorDownloadStoring {}

/// The one download intent the next-in-series automation needs: the whole audiobook.
public protocol SeriesSuccessorDownloadRequesting: Sendable {
  func requestDownload(itemID: String) async throws
}

// MARK: - Reconciler

/// Downloads the next book of the series the listener is a quarter of the way through, once.
///
/// A pass refuses in Low Power Mode, then under `SeriesAutoDownloadPolicy` (the Wi-Fi rule Up Next
/// uses). It reads the base book, then its successor, and requests the successor unless a
/// download row of any origin or a claim already exists. `planAudioDownload` returns silently for
/// an existing row, so this check, and not the request's outcome, is what prevents duplicates.
///
/// A successor is requested at most once, ever: the claim is written after the request and is never
/// removed, so a book the listener deleted or the storage limit evicted does not come back. A
/// failure that says the book can never be planned also writes the claim, so it is not retried on
/// every trigger; a transient one (offline, signed out) writes nothing and is retried on the next.
/// Concurrent callers share one in-flight pass.
public actor SeriesSuccessorDownloadReconciler: CoalescedPassHost {
  private let accountID: Int64?
  private let store: any SeriesSuccessorDownloadStoring
  private let successors: any SeriesSuccessorReading
  private let downloads: any DownloadReading
  private let requesting: any SeriesSuccessorDownloadRequesting
  private let preferences: any SeriesAutoDownloadPolicyProviding
  private let networkConditions: any NetworkConditions
  private let diagnostics: any DiagnosticsRecording
  private let now: @Sendable () -> Date

  var passSlot = CoalescedPassSlot<Void>()
  var joinedFlightCount: Int { passSlot.joinedCount }

  public init(
    accountID: Int64?,
    store: any SeriesSuccessorDownloadStoring,
    successors: any SeriesSuccessorReading,
    downloads: any DownloadReading,
    requesting: any SeriesSuccessorDownloadRequesting,
    preferences: any SeriesAutoDownloadPolicyProviding,
    networkConditions: any NetworkConditions,
    diagnostics: any DiagnosticsRecording = NoOpDiagnosticsRecording(),
    now: @escaping @Sendable () -> Date = Date.init
  ) {
    self.accountID = accountID
    self.store = store
    self.successors = successors
    self.downloads = downloads
    self.requesting = requesting
    self.preferences = preferences
    self.networkConditions = networkConditions
    self.diagnostics = diagnostics
    self.now = now
  }

  /// Runs one pass. Concurrent callers coalesce onto the same in-flight pass.
  public func run() async {
    await runCoalescedPass(policy: .shareInFlight) { await self.perform() }
  }

  /// Runs a pass a moment after the base book last changed. The stream is
  /// `SeriesSuccessorDownloadStore.observeBase()`; it ends with the calling task.
  public func runOnChanges(_ changes: AsyncStream<String?>, debounce: Duration = .seconds(2)) async {
    var pending: Task<Void, Never>?
    for await _ in changes {
      pending?.cancel()
      pending = Task { [weak self] in
        try? await Task.sleep(for: debounce)
        guard Task.isCancelled == false else { return }
        await self?.run()
      }
    }
    pending?.cancel()
  }

  // MARK: Pass

  private func perform() async {
    guard networkConditions.isLowPowerMode == false,
      queueAutoDownloadAdmissionAllowed(
        policy: preferences.seriesAutoDownloadPolicy.admissionPolicy,
        networkConditions: networkConditions)
    else { return }

    let startedAt = now()
    let base: String
    let successor: SeriesSuccessor
    do {
      guard let current = try await store.currentBase(),
        let next = try await successors.successor(afterItem: current)
      else { return }
      base = current
      successor = next
    } catch {
      await recordDiagnostic(failed: true, startedAt: startedAt)
      return
    }
    guard Task.isCancelled == false else { return }

    do {
      guard try await store.hasClaim(serverItemId: successor.serverItemId) == false,
        await downloads.currentItemFormatDownloadStatusAsync(itemId: successor.serverItemId).audio
          == .notDownloaded
      else { return }
    } catch {
      await recordDiagnostic(failed: true, startedAt: startedAt)
      return
    }
    await request(successor, after: base, startedAt: startedAt)
  }

  private func request(_ successor: SeriesSuccessor, after base: String, startedAt: Date) async {
    var failed = false
    do {
      try await requesting.requestDownload(itemID: successor.serverItemId)
      try await store.recordClaim(serverItemId: successor.serverItemId, base: base, at: now())
    } catch {
      failed = true
      if Self.isPermanent(error) {
        try? await store.recordClaim(serverItemId: successor.serverItemId, base: base, at: now())
      }
    }
    await recordDiagnostic(failed: failed, startedAt: startedAt)
  }

  /// Failures that say the book itself cannot be downloaded. Network, sign-in and account removal
  /// failures are not about the book, so they are retried. Matches
  /// `SmartListDownloadReconciler.isPermanent`.
  private static func isPermanent(_ error: any Error) -> Bool {
    switch error as? DownloadPlanningError {
    case .unknownItem, .unknownPodcastEpisode, .episodeUnavailable, .podcastEpisodesUnsupported,
      .metadataValidationFailed:
      true
    case .notAuthenticated, .accountRemovalInProgress, nil:
      false
    }
  }

  private func recordDiagnostic(failed: Bool, startedAt: Date) async {
    guard let accountID else { return }
    await diagnostics.record(
      DiagnosticsEvent(
        category: .download, statusClass: failed ? .clientError : .success,
        durationMilliseconds: SyncEngine.durationMilliseconds(startedAt: startedAt, endedAt: now())),
      accountId: accountID)
  }
}

extension SeriesAutoDownloadPolicy {
  /// `QueueAutoDownloadPolicy` has the same three cases, so the shared Wi-Fi rule takes it.
  var admissionPolicy: QueueAutoDownloadPolicy {
    switch self {
    case .never: .never
    case .wifiOnly: .wifiOnly
    case .always: .always
    }
  }
}
