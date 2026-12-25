import Foundation
import Persistence
import SwiftUI
import UIKit

/// One screen's episode-badge counts, keyed by show item id. Owned by the screen, read by its
/// tiles; never observed per tile.
@MainActor @Observable
final class PodcastEpisodeBadgeCounts {
  private(set) var counts: [String: Int] = [:]
  private(set) var nextBoundary: Date?

  /// A positive count, or nil for zero and for a show whose count is unavailable.
  func count(for itemID: String) -> Int? {
    counts[itemID].flatMap { $0 > 0 ? $0 : nil }
  }

  func clear() {
    if counts.isEmpty == false { counts = [:] }
    if nextBoundary != nil { nextBoundary = nil }
  }

  func observe(_ window: RecentEpisodeWindow, reader: any PodcastShowActivityReading) async {
    for await value in reader.observeRecentUnplayedEpisodes(in: window) {
      // A cancelled task's late value belongs to an old window or a switched-off surface.
      guard !Task.isCancelled else { return }
      if counts != value.counts { counts = value.counts }
      if nextBoundary != value.nextBoundary { nextBoundary = value.nextBoundary }
    }
  }
}

/// SQLite observes writes; the wall clock moves the 30-day window. The observation restarts with
/// a new window when the next counted episode ages out or a future-dated one arrives, on
/// foreground and on a significant time change, as `FinishedObservation` does.
struct PodcastEpisodeBadgeObservation: ViewModifier {
  let counts: PodcastEpisodeBadgeCounts
  let reader: (any PodcastShowActivityReading)?
  let preference: PodcastEpisodeBadgePreference?
  /// False where the surface draws no badge (List, Downloads), so nothing is read there.
  let isVisible: Bool
  @State private var revision = 0
  @Environment(\.scenePhase) private var phase

  private struct Key: Equatable {
    let enabled: Bool
    let revision: Int
  }

  private var enabled: Bool {
    isVisible && reader != nil && preference?.isEnabled == true
  }

  func body(content: Content) -> some View {
    content
      .task(id: Key(enabled: enabled, revision: revision)) {
        guard enabled, let reader, let preference else {
          counts.clear()
          return
        }
        let now = Date()
        let baseline = preference.establishIfNeeded(now: now)
        await counts.observe(RecentEpisodeWindow(baseline: baseline, now: now), reader: reader)
      }
      .task(id: enabled ? counts.nextBoundary : nil) {
        guard enabled, let boundary = counts.nextBoundary else { return }
        do {
          try await Task.sleep(for: .seconds(max(0, boundary.timeIntervalSinceNow) + 0.01))
        } catch { return }
        revision += 1
      }
      .onChange(of: phase) { _, value in if value == .active { revision += 1 } }
      .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
        revision += 1
      }
  }
}
