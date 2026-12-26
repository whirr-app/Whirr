import ABSApi
import Foundation
import Persistence

extension SyncEngine {
  func handleMissingLibrary(_ local: LibraryRecord, accountId: Int64) async {
    guard let libraryRowId = local.id else { return }
    guard let generation = try? await syncRunDAO.nextGenerationAsync(accountId: accountId) else { return }
    let now = clock.now()
    guard
      let run = try? await syncRunDAO.startRunAsync(
        accountId: accountId,
        libraryId: libraryRowId,
        reason: "libraryRemoved",
        generation: generation,
        sortRequested: nil,
        startedAt: now
      ),
      let runId = run.id
    else { return }

    try? await syncRunDAO.finishAsync(
      runId: runId, state: .completed, completedAt: now, errorCategory: nil)
    _ = try? await syncRunDAO.inferDeletionsAsync(
      libraryId: libraryRowId, generation: generation)

    // Tombstone the library row itself, or `search(libraryIDs:query:limit:)` keeps fanning out to
    // a library the server no longer has (deleted or re-created under a new id) and 404s.
    //
    // Marked, never deleted: `library` cascades to `item` and `download`, so a delete would let
    // `DownloadIntegritySweep` reclaim files over an inference one response can reverse.
    // `refreshLibraries` clears the flag when the server lists the library again, keeping the
    // inclusion choice.
    var tombstoned = local
    tombstoned.softDeleted = true
    _ = try? await libraryDAO.upsertAsync(tombstoned)

    await recordSyncRunDiagnostics(accountId: accountId, statusClass: .success, durationMilliseconds: 0)
  }

  private enum RunOutcome {
    case completed
    case shortfall
    case droppedIdentity
    case incomplete
    case unstablePagination

    init(after action: LibraryTraversalPlanner.Action) {
      switch action {
      case .finish(.complete): self = .completed
      case .finish(.abort): self = .unstablePagination
      case .finish(.incomplete(.shortfall, _)): self = .shortfall
      case .finish(.incomplete(.droppedIdentity, _)): self = .droppedIdentity
      // A pending request means the walk stopped before the planner could finish.
      case .requestPage, .finish(.incomplete): self = .incomplete
      }
    }
  }

  /// Walks one library's item pages, returning whether the walk actually ran.
  ///
  /// `false` means this library's item-keyed `/api/me` progress was never applied (the apply is
  /// inside the page loop), so the caller owes it `applyProgressToExistingRows`. Both declines
  /// below are invisible from the call site: the inclusion guard re-reads committed selection and
  /// the backoff gate is engine memory from a previous run. A stopped traversal declines too.
  @discardableResult
  func pullLibrary(
    account: TokenAccount,
    library: Library,
    libraryRowId: Int64,
    accountId: Int64,
    reason: String,
    progress snapshot: ProgressByIdentity,
    honorsMinimumInterval: Bool
  ) async -> Bool {
    guard
      let run = await startLibraryRun(
        library: library, libraryRowId: libraryRowId, accountId: accountId,
        reason: reason, honorsMinimumInterval: honorsMinimumInterval)
    else { return false }

    var planner = LibraryTraversalPlanner(pageSize: pageLimit)
    var action = planner.start()
    var failureCategory: String?
    var decodeDiagnosticsHit = false

    while case .requestPage(let pageNumber) = action {
      // Shutdown or run cancellation ends the walk here: the page already awaiting a response
      // is the last one, and the run ends `incomplete`.
      guard isTraversalStopped == false else { break }
      // A selection write may have committed while the previous page was in flight. Only the
      // request already awaiting a response may follow it.
      guard await isLibraryIncluded(accountId: accountId, serverLibraryID: library.id) else {
        break
      }
      let decodeDiagnostics = DecodeDiagnostics()
      let page: LibraryItemsPage
      do {
        page = try await client.listLibraryItems(
          account: account,
          library: library.id,
          page: pageNumber,
          limit: pageLimit,
          sort: Self.requestedSort,
          diagnostics: decodeDiagnostics
        )
      } catch {
        failureCategory = Self.errorCategory(for: error)
        break
      }
      if decodeDiagnostics.entries.isEmpty == false {
        decodeDiagnosticsHit = true
      }

      do {
        let savedItems = try await saveLibraryPage(
          page, pageNumber: pageNumber, library: library, libraryRowId: libraryRowId,
          accountId: accountId, runId: run.id, generation: run.generation)
        await applyPageProgress(savedItems, library: library, accountId: accountId, snapshot: snapshot)
      } catch {
        failureCategory = "persistenceFailure"
        break
      }

      action = planner.handle(
        LibraryTraversalPlanner.PageResponse(
          pageNumber: pageNumber, itemIds: page.items.map(\.id), reportedTotal: page.total,
          wireCount: page.items.count + page.droppedCount))
    }

    await finishLibraryRun(
      runId: run.id, generation: run.generation, startedAt: run.startedAt,
      accountId: accountId, libraryRowId: libraryRowId, runOutcome: RunOutcome(after: action),
      failureCategory: failureCategory, decodeDiagnosticsHit: decodeDiagnosticsHit)
    return true
  }

  private func startLibraryRun(
    library: Library, libraryRowId: Int64, accountId: Int64, reason: String,
    honorsMinimumInterval: Bool
  ) async -> (id: Int64, generation: Int, startedAt: Date)? {
    guard isTraversalStopped == false else { return nil }
    guard await isLibraryIncluded(accountId: accountId, serverLibraryID: library.id) else { return nil }
    let startedAt = clock.now()
    if let allowed = nextAttemptAllowedAtByLibraryRowId[libraryRowId], startedAt < allowed {
      return nil
    }
    // The foreground interval also applies after a shortfall or dropped identity.
    // Pull-to-refresh, library selection and discovery are never gated here: the user asked.
    //
    // The source is engine memory, not `syncRun`: `handleMissingLibrary` writes a `.completed`
    // zero-page run ("libraryRemoved") that a `syncRun` gate would read as "recently traversed",
    // skipping the pass that revives a re-listed library's items.
    if honorsMinimumInterval, let lastCompleted = lastCompletedTraversalAtByLibraryRowId[libraryRowId],
      startedAt.timeIntervalSince(lastCompleted) < Self.minimumForegroundTraversalInterval
    {
      return nil
    }

    guard let generation = try? await syncRunDAO.nextGenerationAsync(accountId: accountId) else {
      return nil
    }
    guard
      let run = try? await syncRunDAO.startRunAsync(
        accountId: accountId,
        libraryId: libraryRowId,
        reason: reason,
        generation: generation,
        sortRequested: Self.requestedSort,
        startedAt: startedAt
      ),
      let runId = run.id
    else { return nil }
    return (runId, generation, startedAt)
  }

  private func saveLibraryPage(
    _ page: LibraryItemsPage, pageNumber: Int, library: Library, libraryRowId: Int64,
    accountId: Int64, runId: Int64, generation: Int
  ) async throws -> [ItemRecord] {
    // Preserve `addedAt` when a page omits it (e.g. a trimmed/older server response shape).
    // Needs the existing row's value up front, which the pure `mapItem` cannot see.
    let existingMetadataById =
      (try? await itemDAO.preservedMetadataByServerItemIdAsync(
        libraryId: libraryRowId, serverItemIds: page.items.map(\.id))) ?? [:]
    var pulledItems: [ItemRecord] = []
    pulledItems.reserveCapacity(page.items.count)
    for summary in page.items {
      if let item = Self.mapItem(
        summary, library: library, accountId: accountId, libraryId: libraryRowId,
        existingMetadata: existingMetadataById[summary.id])
      {
        pulledItems.append(item)
      }
    }

    return try await syncRunDAO.applyPageAsync(
      runId: runId,
      accountId: accountId,
      libraryId: libraryRowId,
      generation: generation,
      items: pulledItems,
      pageNumber: pageNumber,
      fetchedAt: clock.now(),
      resultCategory: nil
    )
  }

  private func applyPageProgress(
    _ savedItems: [ItemRecord], library: Library, accountId: Int64, snapshot: ProgressByIdentity
  ) async {
    // Decide every item's outcome first (reads only), then commit the page in one transaction:
    // each commit re-runs every open `ValueObservation`, so per-item commits would cost a
    // full-library refetch and list diff each. `/api/me` is account-wide and the library may
    // have been excluded mid-flight, so skip its progress once the selection drops it.
    guard await isLibraryIncluded(accountId: accountId, serverLibraryID: library.id) else { return }
    var resolutions: [MediaProgressDAO.PulledCompositeResolution] = []
    var conflicts: [MediaProgressDAO.PulledCompositeConflict] = []
    for saved in savedItems {
      guard let itemRowId = saved.id, let progress = snapshot.itemByID[saved.serverItemId]
      else { continue }
      switch await progressOutcome(
        accountId: accountId, itemRowId: itemRowId, progress: progress,
        duration: saved.durationSeconds,
        observedRowIDs: snapshot.itemRowIDs[saved.serverItemId] ?? [],
        snapshotIsComplete: snapshot.isComplete)
      {
      case let outcome?:
        if let resolution = outcome.resolution { resolutions.append(resolution) }
        if let conflict = outcome.conflict { conflicts.append(conflict) }
      case nil: break
      }
    }
    try? await mediaProgressDAO.applyPulledCompositeProgressAsync(
      accountId: accountId, resolutions: resolutions, conflicts: conflicts)
  }

  private func finishLibraryRun(
    runId: Int64, generation: Int, startedAt: Date, accountId: Int64,
    libraryRowId: Int64, runOutcome: RunOutcome, failureCategory: String?, decodeDiagnosticsHit: Bool
  ) async {
    let completedAt = clock.now()
    let runState: SyncRunState
    switch runOutcome {
    // A walk that reached the server's end is current for browse status even when it cannot
    // prove deletions. Recording it incomplete would leave a library with one permanently
    // malformed row or an overcounted total marked stale/offline forever.
    case .completed, .shortfall, .droppedIdentity: runState = .completed
    case .incomplete: runState = .incomplete
    case .unstablePagination: runState = .unstablePagination
    }
    try? await syncRunDAO.finishAsync(
      runId: runId, state: runState, completedAt: completedAt, errorCategory: failureCategory)

    if runOutcome == .completed && !decodeDiagnosticsHit {
      _ = try? await syncRunDAO.inferDeletionsAsync(
        libraryId: libraryRowId, generation: generation)
    }

    switch runOutcome {
    case .completed, .shortfall, .droppedIdentity:
      // A recurring bad row or count must not hold manual refresh behind failure backoff.
      backoffByLibraryRowId.removeValue(forKey: libraryRowId)
      nextAttemptAllowedAtByLibraryRowId.removeValue(forKey: libraryRowId)
      lastCompletedTraversalAtByLibraryRowId[libraryRowId] = completedAt
    case .incomplete, .unstablePagination:
      var backoff = backoffByLibraryRowId[libraryRowId] ?? ABSApi.BackoffPolicy()
      let delay = backoff.nextDelay(randomUnit: randomSource())
      backoffByLibraryRowId[libraryRowId] = backoff
      nextAttemptAllowedAtByLibraryRowId[libraryRowId] = completedAt.addingTimeInterval(delay)
    }

    await recordSyncRunDiagnostics(
      accountId: accountId,
      statusClass: failureCategory == nil ? .success : .transportError,
      durationMilliseconds: Self.durationMilliseconds(startedAt: startedAt, endedAt: completedAt)
    )
    if runOutcome == .shortfall {
      await diagnostics.record(
        DiagnosticsEvent(
          category: .libraryItemShortfall, statusClass: .serverError, durationMilliseconds: 0,
          endpointTemplate: EndpointTemplate("/api/libraries/:id/items")),
        accountId: accountId)
    }
    if decodeDiagnosticsHit {
      await diagnostics.record(
        DiagnosticsEvent(
          category: .decodeDiagnostic,
          statusClass: .success,
          durationMilliseconds: 0,
          endpointTemplate: EndpointTemplate("/api/libraries/:id/items")
        ),
        accountId: accountId
      )
    }
  }

  private func recordSyncRunDiagnostics(
    accountId: Int64, statusClass: DiagnosticsStatusClass, durationMilliseconds: Double
  ) async {
    await diagnostics.record(
      DiagnosticsEvent(
        category: .syncRun,
        statusClass: statusClass,
        durationMilliseconds: durationMilliseconds,
        endpointTemplate: EndpointTemplate("/api/libraries/:id/items")
      ),
      accountId: accountId
    )
  }

  private static func errorCategory(for error: Error) -> String {
    guard let apiError = error as? APIError else { return "unknown" }
    switch apiError {
    case .transport: return "transport"
    case .badRequest: return "badRequest"
    case .unauthorized: return "unauthorized"
    case .forbidden: return "forbidden"
    case .notFound: return "notFound"
    case .payloadTooLarge: return "payloadTooLarge"
    case .rateLimited: return "rateLimited"
    case .serverFailure: return "serverFailure"
    case .unexpectedStatus: return "unexpectedStatus"
    case .decoding: return "decoding"
    case .ambiguousLocalSessionResponse: return "ambiguousLocalSessionResponse"
    case .incompatibleServer: return "incompatibleServer"
    case .invalidServerConfiguration: return "invalidServerConfiguration"
    case .cancelled: return "cancelled"
    }
  }
}
