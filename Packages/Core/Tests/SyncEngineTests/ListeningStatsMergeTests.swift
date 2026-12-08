import Foundation
import Persistence
import Testing

@testable import SyncEngine

/// The server's stats and the device's native listening ledger as one snapshot.
@Suite struct ListeningStatsMergeTests {

  private static let fetchedAt = Date(timeIntervalSince1970: 1_793_000_000)
  private static let now = Date(timeIntervalSince1970: 1_794_000_000)

  @Test func bothEmptyIsNil() {
    #expect(ListeningStatsMerge.merge(server: nil, native: .empty, now: Self.now) == nil)
  }

  @Test func serverOnlyIsTheServerSnapshotUnchanged() {
    let server = Self.server()
    let merged = ListeningStatsMerge.merge(server: server, native: .empty, now: Self.now)
    #expect(merged == server)
    #expect(merged?.includesNativeListening == false)
  }

  /// A native show outside the retained titles still counts as native listening for the footnote.
  @Test func nativeListeningIsFlaggedWhenItsShowsAreNotRetained() throws {
    let serverTitles = (0..<ListeningStatsCoordinator.retainedTitles).map {
      ListeningStatsSnapshot.Title(serverItemId: "i\($0)", title: nil, author: nil, seconds: 10_000)
    }
    let server = ListeningStatsSnapshot(
      fetchedAt: Self.fetchedAt, totalSeconds: 500_000, days: [], weekdaySeconds: [:], titles: serverTitles)

    let merged = try #require(ListeningStatsMerge.merge(server: server, native: Self.native(), now: Self.now))
    #expect(merged.titles.allSatisfy { $0.serverItemId != nil })
    #expect(merged.includesNativeListening)
  }

  /// No server snapshot yet (before the first fetch, or one that never succeeded): the card shows
  /// native listening rather than nothing.
  @Test func nativeOnlyIsTheLedgerAssembledNow() throws {
    let merged = try #require(
      ListeningStatsMerge.merge(server: nil, native: Self.native(), now: Self.now))

    #expect(merged.fetchedAt == Self.now)
    #expect(merged.includesNativeListening)
    #expect(merged.totalSeconds == 300)
    #expect(merged.days == [.init(date: "2026-11-05", seconds: 100), .init(date: "2026-11-06", seconds: 200)])
    #expect(merged.weekdaySeconds == [5: 100, 6: 200])
    #expect(
      merged.titles == [
        .init(
          source: .native(feedFingerprint: "fp-a"), title: "Show A", author: "Host",
          seconds: 300)
      ])
  }

  @Test func bothSumOnASharedDayAndKeepTheServerFetchTime() throws {
    let merged = try #require(
      ListeningStatsMerge.merge(server: Self.server(), native: Self.native(), now: Self.now))

    #expect(merged.fetchedAt == Self.fetchedAt, "staleness keeps describing the server figures")
    #expect(merged.totalSeconds == 1_320)
    #expect(
      merged.days == [
        .init(date: "2026-11-04", seconds: 600),
        .init(date: "2026-11-05", seconds: 520),
        .init(date: "2026-11-06", seconds: 200),
      ], "oldest first")
    #expect(merged.weekdaySeconds == [4: 600, 5: 520, 6: 200])
  }

  @Test func titlesInterleaveLargestFirst() throws {
    let merged = try #require(
      ListeningStatsMerge.merge(server: Self.server(), native: Self.native(), now: Self.now))
    #expect(merged.titles.map(\.id) == ["book", "native:fp-a", "small"])
  }

  @Test func daysKeepTheMostRecentRetainedDays() throws {
    let days = (0..<500).map { offset in
      NativeListeningTotals.Day(dayKey: Self.key(dayOffset: offset), seconds: 60)
    }
    let native = NativeListeningTotals(
      days: days, shows: [.init(feedFingerprint: "fp", title: nil, author: nil, seconds: 30_000)],
      weekdaySeconds: [:], totalSeconds: 30_000, lastCreditedAt: nil)

    let merged = try #require(
      ListeningStatsMerge.merge(server: nil, native: native, now: Self.now))
    #expect(merged.days.count == ListeningStatsCoordinator.retainedDays)
    #expect(merged.days.first?.date == Self.key(dayOffset: 100))
    #expect(merged.days.last?.date == Self.key(dayOffset: 499))
  }

  @Test func titlesKeepTheLargestRetainedTitles() throws {
    let shows = (0..<60).map { index in
      NativeListeningTotals.Show(
        feedFingerprint: "fp-\(index)", title: "S\(index)", author: nil, seconds: Double(2_000 - index))
    }
    let native = NativeListeningTotals(
      days: [.init(dayKey: "2026-11-05", seconds: 1)], shows: shows, weekdaySeconds: [:],
      totalSeconds: 1, lastCreditedAt: nil)

    let merged = try #require(
      ListeningStatsMerge.merge(server: Self.server(), native: native, now: Self.now))
    #expect(merged.titles.count == ListeningStatsCoordinator.retainedTitles)
    #expect(merged.titles.first?.id == "native:fp-0")
    #expect(merged.includesNativeListening)
  }

  // MARK: - Fixtures

  private static func server() -> ListeningStatsSnapshot {
    ListeningStatsSnapshot(
      fetchedAt: fetchedAt, totalSeconds: 1_020,
      days: [.init(date: "2026-11-04", seconds: 600), .init(date: "2026-11-05", seconds: 420)],
      weekdaySeconds: [4: 600, 5: 420],
      titles: [
        .init(serverItemId: "book", title: "Book", author: "Ada", seconds: 1_000),
        .init(serverItemId: "small", title: "Small", author: nil, seconds: 20),
      ])
  }

  private static func native() -> NativeListeningTotals {
    NativeListeningTotals(
      days: [.init(dayKey: "2026-11-05", seconds: 100), .init(dayKey: "2026-11-06", seconds: 200)],
      shows: [.init(feedFingerprint: "fp-a", title: "Show A", author: "Host", seconds: 300)],
      weekdaySeconds: [5: 100, 6: 200], totalSeconds: 300,
      lastCreditedAt: Date(timeIntervalSince1970: 1_793_500_000))
  }

  private static func key(dayOffset: Int) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let start = calendar.date(from: DateComponents(year: 2025, month: 1, day: 1))!
    let date = calendar.date(byAdding: .day, value: dayOffset, to: start)!
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
  }
}
