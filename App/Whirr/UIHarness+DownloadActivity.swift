#if DEBUG || PERF_INVESTIGATION
  import Foundation
  import Persistence

  /// `DownloadActivityReading` fake for the shell indicator and the Downloading section. Empty
  /// unless `WHIRR_UI_HARNESS_STORAGE=downloading`, which shows one of each kind and source:
  /// Dune downloading by hand, a server episode from Up Next, a native episode from new-episode
  /// download with no declared length, and The Hobbit paused from Saved for Later.
  ///
  /// Bytes grow with time since launch at a steady rate per entry, so the exact read that Downloads
  /// samples each second derives a real speed. Each moving entry holds short of done, so the rows
  /// stay in the section for a capture.
  struct HarnessDownloadActivityReading: DownloadActivityReading {
    private static let start = Date()

    private struct Moving {
      let total: Int64?
      let startBytes: Int64
      let bytesPerSecond: Int64

      func received(after elapsed: TimeInterval) -> Int64 {
        let grown = startBytes + Int64(elapsed * Double(bytesPerSecond))
        guard let total else { return grown }
        return min(grown, total * 88 / 100)
      }
    }

    private static let dune = Moving(
      total: 312_000_000, startBytes: 37_000_000, bytesPerSecond: 3_100_000)
    private static let serverEpisode = Moving(
      total: 64_000_000, startBytes: 8_000_000, bytesPerSecond: 1_200_000)
    private static let nativeEpisode = Moving(
      total: nil, startBytes: 2_000_000, bytesPerSecond: 800_000)

    func observeDownloadActivity() -> AsyncStream<[DownloadActivityEntry]> {
      guard HarnessStorageReading.isDownloadingScenario else { return AsyncStream { $0.yield([]) } }
      return AsyncStream { continuation in
        let task = Task {
          while !Task.isCancelled {
            continuation.yield(Self.entries())
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
          }
        }
        continuation.onTermination = { _ in task.cancel() }
      }
    }

    func currentDownloadActivity() async throws -> [DownloadActivityEntry] {
      guard HarnessStorageReading.isDownloadingScenario else { return [] }
      return Self.entries()
    }

    private static func entries() -> [DownloadActivityEntry] {
      let elapsed = Date().timeIntervalSince(start)
      return [
        entry(
          id: "item:\(HarnessStorageReading.downloadingActiveItemID)", kind: .audiobook,
          itemID: HarnessStorageReading.downloadingActiveItemID, title: "Dune",
          subtitle: "Frank Herbert", moving: dune, elapsed: elapsed, source: nil),
        entry(
          id: "episode:harness-podcast/harness-up-next", kind: .episode,
          itemID: "harness-podcast", episodeID: "harness-up-next",
          title: "The Long Way Round", subtitle: "Slow Radio", moving: serverEpisode,
          elapsed: elapsed, source: .upNext),
        entry(
          id: "episode:rss:42/harness-new", kind: .episode, itemID: "rss:42",
          episodeID: "harness-new", title: "Field Notes, Episode 12", subtitle: "Field Notes",
          moving: nativeEpisode, elapsed: elapsed, source: .newEpisode),
        DownloadActivityEntry(
          id: "item:\(HarnessStorageReading.downloadingPausedItemID)", kind: .audiobook,
          itemID: HarnessStorageReading.downloadingPausedItemID, episodeID: nil,
          title: "The Hobbit", subtitle: "J.R.R. Tolkien", artworkURL: nil, status: .paused,
          source: .savedForLater, receivedBytes: 29_000_000, expectedBytes: 88_000_000),
      ]
    }

    private static func entry(
      id: String, kind: DownloadActivityEntry.Kind, itemID: String, episodeID: String? = nil,
      title: String, subtitle: String, moving: Moving, elapsed: TimeInterval,
      source: DownloadRequestSource?
    ) -> DownloadActivityEntry {
      let received = moving.received(after: elapsed)
      let fraction = moving.total.map { Double(received) / Double($0) } ?? 0
      return DownloadActivityEntry(
        id: id, kind: kind, itemID: itemID, episodeID: episodeID, title: title,
        subtitle: subtitle, artworkURL: nil, status: .downloading(progressFraction: fraction),
        source: source, receivedBytes: received, expectedBytes: moving.total)
    }
  }
#endif
