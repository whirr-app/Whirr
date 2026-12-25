import AppModel
import Foundation
import Persistence
import PodcastFeeds

enum PodcastSearchViewPresentation {
  static let showsTitle = "Shows"
  static let episodesTitle = "Episodes"
  static let loadingMoreLabel = "Loading more episodes"

  static func localQuery(_ value: String) -> String {
    guard case .term = PodcastSearchInput(value) else { return "" }
    return value
  }

  /// "Show · 12 Mar 2026 · 45m", skipping what the feed did not give.
  static func episodeDetail(_ episode: RSSSearchEpisode) -> String {
    var parts = [episode.showTitle]
    if let publishedAt = episode.publishedAt {
      parts.append(publishedAt.formatted(date: .abbreviated, time: .omitted))
    }
    if let seconds = episode.durationSeconds, seconds.isFinite, seconds > 0 {
      parts.append(DurationText.short(seconds))
    }
    return parts.filter { $0.isEmpty == false }.joined(separator: " · ")
  }
}
