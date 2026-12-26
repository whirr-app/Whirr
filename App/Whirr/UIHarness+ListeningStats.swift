#if DEBUG || PERF_INVESTIGATION
  import AppModel
  import Foundation
  import Persistence
  import SwiftUI
  import SyncEngine

  struct HarnessStatsScreen: View {
    let session: UIHarnessSession
    @State private var model = ListeningStatsModel(
      stats: HarnessListeningStatsProviding(snapshot: UIHarnessFixtures.dashboardStats(now: UIHarnessFixtures.homeNow)))

    var body: some View {
      NavigationStack {
        ListeningStatsView(
          model: model, nativePodcastsEnabled: false, coverClient: session.coverClient,
          catalogued: { id in
            guard id != "stats-3" else { return nil }
            let book = id == UIHarnessFixtures.itemID
            return ItemSummary(
              serverItemId: id, mediaKind: book ? "book" : "podcast",
              title: book ? "The Harness Book" : "Ocean Signals", author: nil,
              durationSeconds: nil, category: book ? .audiobook : .podcast)
          }, onSelectItem: { _ in })
      }
      .preferredColorScheme(UIHarness.harnessColorScheme)
    }
  }

  /// A fixed listening-stats snapshot, so Home's card and the Stats screen render without a server.
  nonisolated struct HarnessListeningStatsProviding: ListeningStatsProviding {
    let snapshot: ListeningStatsSnapshot

    func cachedListeningStats() async -> ListeningStatsSnapshot? { snapshot }

    func refreshListeningStats(
      trigger: ListeningStatsRefreshTrigger, beforeFetch: @escaping @concurrent @Sendable () async -> Void
    ) async -> Bool { true }
  }

  extension UIHarness {
    /// A stats model over the fixture snapshot: titles, a fortnight of days and every weekday.
    @MainActor
    static func makeListeningStatsModel(now: Date = UIHarnessFixtures.homeNow) -> ListeningStatsModel {
      ListeningStatsModel(stats: HarnessListeningStatsProviding(snapshot: UIHarnessFixtures.listeningStats(now: now)))
    }
  }

  extension UIHarnessFixtures {
    /// A longer history exercises all chart columns and reflow when the simulator rotates.
    nonisolated static func dashboardStats(now: Date) -> ListeningStatsSnapshot {
      let calendar = Calendar(identifier: .gregorian)
      let formatter = DateFormatter()
      formatter.calendar = calendar
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.dateFormat = "yyyy-MM-dd"
      var weekdays: [Int: Double] = [:]
      let days = (0..<180).reversed().map { offset in
        let date = calendar.date(byAdding: .day, value: -offset, to: now) ?? now
        let minutes = offset > 41 && offset.isMultiple(of: 7) ? 0 : 12 + (offset * 79 + 23) % 137
        let seconds = Double(minutes * 60)
        weekdays[calendar.component(.weekday, from: date), default: 0] += seconds
        return ListeningStatsSnapshot.Day(date: formatter.string(from: date), seconds: seconds)
      }
      return ListeningStatsSnapshot(
        fetchedAt: now, totalSeconds: days.reduce(0) { $0 + $1.seconds },
        days: days, weekdaySeconds: weekdays, titles: listeningStats(now: now).titles)
    }

    nonisolated static func listeningStats(now: Date) -> ListeningStatsSnapshot {
      let calendar = Calendar(identifier: .gregorian)
      let formatter = DateFormatter()
      formatter.calendar = calendar
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.dateFormat = "yyyy-MM-dd"
      let days = (0..<14).reversed().map { offset in
        let date = calendar.date(byAdding: .day, value: -offset, to: now) ?? now
        return ListeningStatsSnapshot.Day(date: formatter.string(from: date), seconds: Double(1_200 + offset * 300))
      }
      let titles = [
        ListeningStatsSnapshot.Title(
          serverItemId: itemID, title: "The Harness Book", author: "A. Harness", seconds: 36_000),
        ListeningStatsSnapshot.Title(
          serverItemId: "stats-2", title: "Second Most Listened", author: "B. Author", seconds: 18_000),
        ListeningStatsSnapshot.Title(
          serverItemId: "stats-3", title: "Third Most Listened", author: "C. Author", seconds: 9_000),
      ]
      return ListeningStatsSnapshot(
        fetchedAt: now, totalSeconds: days.reduce(0) { $0 + $1.seconds },
        days: days,
        weekdaySeconds: Dictionary(uniqueKeysWithValues: (1...7).map { ($0, Double($0) * 1_800) }),
        titles: titles)
    }
  }
#endif
