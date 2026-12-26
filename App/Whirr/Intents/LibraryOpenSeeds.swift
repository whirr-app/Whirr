import Foundation
import Persistence

/// Gives a book or show open the summary its screen would load first, so the first frame is the
/// page and not a loading state. Both reads are the detail screen's own single-row projections;
/// nothing here is built from the Spotlight row.
struct LibraryOpenSeeds {
  /// How long an open may wait for its summary. The observations retry a failed read forever, and
  /// an open must never hang on display data: past this it goes ahead without a seed.
  nonisolated static let limit: Duration = .milliseconds(150)

  let library: any LibraryReading
  let nativeShows: any NativePodcastShowsReading

  func fill(_ request: LibraryOpenRequest, within limit: Duration = Self.limit) async -> LibraryOpenRequest {
    switch request {
    case .book(let id, _): .book(id, seed: await summary(id, within: limit))
    case .show(let id, _): .show(id, seed: await summary(id, within: limit))
    case .episode, .author, .series, .search: request
    }
  }

  private func summary(_ itemID: String, within limit: Duration) async -> ItemSummary? {
    let stream: AsyncStream<ItemSummary?>
    switch PodcastSourceIdentity(itemId: itemID)?.source {
    case .abs: stream = library.observeItemDetail(itemId: itemID)
    case .rss: stream = nativeShows.observeShow(itemId: itemID)
    case nil: return nil
    }
    return await withTaskGroup(of: ItemSummary?.self) { group in
      group.addTask {
        for await value in stream { return value }
        return nil
      }
      group.addTask {
        try? await Task.sleep(for: limit)
        return nil
      }
      defer { group.cancelAll() }
      return await group.next() ?? nil
    }
  }
}
