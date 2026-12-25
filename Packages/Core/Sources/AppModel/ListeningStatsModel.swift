import Foundation
import Observation
import Persistence
import SyncEngine

/// Home's listening-stats card and the Stats screen.
///
/// Cache-then-refresh like `ItemHistoryModel`: the stored snapshot is summarised first, so figures
/// show offline and at once. A failed refresh keeps the cached figures and sets `isStale`.
/// Overlapping refreshes need no coalescing: the provider shares one request between them.
/// Native listening on this device changes the figures between refreshes, so a view on screen
/// also follows `observeNativeChanges()`.
@MainActor
@Observable
public final class ListeningStatsModel {
  /// Native listening republishes at most this often while a stats view is on screen.
  public static let nativeRepublishInterval: TimeInterval = 60

  /// `nil` until a snapshot exists for the account.
  public private(set) var summary: ListeningStatsSummary? {
    didSet { hasSummary = summary != nil }
  }
  /// Whether `summary` exists, for a page that only places the card. Reading `summary` there would
  /// re-run the page for every new figure, about once a minute while something plays.
  public private(set) var hasSummary = false
  /// `true` after a refresh failed, until one succeeds.
  public private(set) var isStale = false
  public private(set) var isRefreshing = false
  /// Advances when a refresh succeeds or native listening is cleared: the changes a reader that
  /// does not follow per-minute native republishes (the widget) must still pick up.
  public private(set) var statsRevision = 0

  private let stats: any ListeningStatsProviding
  private let uploadDrain: @Sendable () async -> Void
  private let now: () -> Date
  private let calendar: Calendar
  private let sleep: @Sendable (TimeInterval) async throws -> Void
  /// Shared by every view following native changes, so Home and Stats on screen together still
  /// republish at most once an interval.
  @ObservationIgnored private var nativeObserverCount = 0
  @ObservationIgnored private var lastNativePublish: Date?
  @ObservationIgnored private var pendingNativePublish: Task<Void, Never>?

  public init(
    stats: any ListeningStatsProviding,
    uploadDrain: @escaping @Sendable () async -> Void = {},
    now: @escaping () -> Date = { Date() },
    calendar: Calendar = .autoupdatingCurrent,
    sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
  ) {
    self.stats = stats
    self.uploadDrain = uploadDrain
    self.now = now
    self.calendar = calendar
    self.sleep = sleep
  }

  /// Publishes the cached figures, then refreshes. The upload drain runs only if a request is
  /// actually made, so locally recorded listening is on the server before it is counted.
  public func refresh(trigger: ListeningStatsRefreshTrigger) async {
    await publishCached()
    isRefreshing = true
    let succeeded = await stats.refreshListeningStats(trigger: trigger, beforeFetch: uploadDrain)
    isRefreshing = false
    isStale = !succeeded
    if succeeded {
      await publishCached()
      statsRevision &+= 1
    }
  }

  /// Deletes this device's native listening history, then republishes. Returns whether the
  /// ledger was cleared. Server figures, episode progress and time saved are untouched.
  @discardableResult
  public func clearNativeListeningHistory() async -> Bool {
    do {
      try await stats.clearNativeListening()
    } catch {
      return false
    }
    await republish()
    statsRevision &+= 1
    return true
  }

  /// After a backup restore added or raised native listening: republishes and advances
  /// `statsRevision`, as Clear does, so the card and the widget re-read at once. The Backups screen
  /// is not a stats view, so no native observer is running to notice.
  public func nativeListeningRestored() async {
    await republish()
    statsRevision &+= 1
  }

  /// Re-reads the cached figures without a refresh, after a change the provider cannot announce,
  /// such as clearing the native listening history.
  public func republish() async {
    await publishCached()
  }

  /// Republishes as native listening on this device changes, at most once a
  /// `nativeRepublishInterval`; a change inside the interval publishes when it ends. Runs until
  /// the calling task is cancelled, so a view runs it from `.task` while it is on screen.
  public func observeNativeChanges() async {
    nativeObserverCount += 1
    defer {
      nativeObserverCount -= 1
      if nativeObserverCount == 0 {
        pendingNativePublish?.cancel()
        pendingNativePublish = nil
      }
    }
    for await _ in stats.nativeListeningChanges() {
      await nativeListeningChanged()
    }
  }

  private func nativeListeningChanged() async {
    // A clock that moved back counts as the interval having passed.
    if let lastNativePublish {
      let elapsed = now().timeIntervalSince(lastNativePublish)
      if elapsed >= 0, elapsed < Self.nativeRepublishInterval {
        scheduleNativePublish(after: Self.nativeRepublishInterval - elapsed)
        return
      }
    }
    await publishNative()
  }

  private func scheduleNativePublish(after delay: TimeInterval) {
    guard pendingNativePublish == nil else { return }
    pendingNativePublish = Task { [sleep] in
      do { try await sleep(delay) } catch { return }
      guard Task.isCancelled == false else { return }
      self.pendingNativePublish = nil
      await self.publishNative()
    }
  }

  private func publishNative() async {
    lastNativePublish = now()
    await publishCached()
  }

  /// Nil empties the figures: a Clear that leaves no listening at all must empty the card.
  private func publishCached() async {
    guard let snapshot = await stats.cachedListeningStats() else {
      summary = nil
      return
    }
    summary = ListeningStatsSummary.make(snapshot: snapshot, now: now(), calendar: calendar)
  }
}
