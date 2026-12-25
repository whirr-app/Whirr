import Foundation
import Persistence

/// The server's stats with the device's native listening added: what Home, the Stats screen and
/// the widget read. Refreshes still go to the server provider alone, so its appearance throttle
/// reads its own stored row and a native-only snapshot never suppresses a server fetch.
///
/// A `nil` server is a graph with no Audiobookshelf account: the ledger is the whole figure, and a
/// refresh reports success without a request.
public struct MergedListeningStatsProvider: ListeningStatsProviding {
  private let server: (any ListeningStatsProviding)?
  private let ledger: any NativeListeningLedgerStoring
  private let calendar: @Sendable () -> Calendar
  private let now: @Sendable () -> Date

  public init(
    server: (any ListeningStatsProviding)?,
    ledger: any NativeListeningLedgerStoring,
    calendar: @escaping @Sendable () -> Calendar = { .autoupdatingCurrent },
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.server = server
    self.ledger = ledger
    self.calendar = calendar
    self.now = now
  }

  /// A ledger that cannot be read contributes nothing rather than hiding the server figures.
  public func cachedListeningStats() async -> ListeningStatsSnapshot? {
    let serverSnapshot = await server?.cachedListeningStats()
    let native = (try? await ledger.totals(calendar: calendar())) ?? .empty
    return ListeningStatsMerge.merge(server: serverSnapshot, native: native, now: now())
  }

  /// With no server there is no request to make and nothing for `beforeFetch` to upload before, so
  /// the ledger is already current and the refresh reports success.
  @discardableResult
  public func refreshListeningStats(
    trigger: ListeningStatsRefreshTrigger, beforeFetch: @escaping @Sendable () async -> Void
  ) async -> Bool {
    guard let server else { return true }
    return await server.refreshListeningStats(trigger: trigger, beforeFetch: beforeFetch)
  }

  public func nativeListeningChanges() -> AsyncStream<Void> {
    ledger.changes()
  }

  public func clearNativeListening() async throws {
    try await ledger.clear()
  }
}

/// Pure: one snapshot from the server's and the ledger's figures.
enum ListeningStatsMerge {
  /// Nil only when both are empty. Day keys from the two sources share one `YYYY-MM-DD` form, so
  /// a day both counted sums on its key. The ledger has already folded its weekdays across every
  /// day it holds, so the weekday chart's "all time" stays true past the 400 days kept here.
  static func merge(
    server: ListeningStatsSnapshot?, native: NativeListeningTotals, now: Date
  ) -> ListeningStatsSnapshot? {
    guard native.isEmpty == false else { return server }

    var secondsByDay: [String: Double] = [:]
    for day in server?.days ?? [] { secondsByDay[day.date, default: 0] += day.seconds }
    for day in native.days { secondsByDay[day.dayKey, default: 0] += day.seconds }
    let days = secondsByDay.keys.sorted().suffix(ListeningStatsCoordinator.retainedDays).map {
      ListeningStatsSnapshot.Day(date: $0, seconds: secondsByDay[$0] ?? 0)
    }

    let weekdaySeconds = (server?.weekdaySeconds ?? [:])
      .merging(native.weekdaySeconds, uniquingKeysWith: +)

    let nativeTitles = native.shows.map {
      ListeningStatsSnapshot.Title(
        source: .native(feedFingerprint: $0.feedFingerprint), title: $0.title, author: $0.author,
        seconds: $0.seconds)
    }
    // Stable on a tie: server titles keep their order ahead of native ones.
    let titles = ((server?.titles ?? []) + nativeTitles).enumerated()
      .sorted { lhs, rhs in
        lhs.element.seconds != rhs.element.seconds
          ? lhs.element.seconds > rhs.element.seconds : lhs.offset < rhs.offset
      }
      .prefix(ListeningStatsCoordinator.retainedTitles)
      .map(\.element)

    return ListeningStatsSnapshot(
      fetchedAt: server?.fetchedAt ?? now,
      totalSeconds: (server?.totalSeconds ?? 0) + native.totalSeconds,
      days: Array(days),
      weekdaySeconds: weekdaySeconds,
      titles: Array(titles),
      includesNativeListening: true)
  }
}
