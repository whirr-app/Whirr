import Foundation

/// The fixed instants one recent-release count is evaluated at. A `ValueObservation` re-runs only
/// on database change, so a caller restarts the observation with a new window at each boundary.
public struct RecentEpisodeWindow: Sendable, Hashable {
  /// Elapsed time, so a daylight-saving change cannot add or remove an hour.
  public static let length: TimeInterval = 30 * 24 * 60 * 60

  /// The device's first foreground session with badges. Nothing published at or before it counts.
  public let baseline: Date
  public let now: Date

  public init(baseline: Date, now: Date) {
    self.baseline = baseline
    self.now = now
  }

  /// Exclusive. An RSS feed raises it further to its own `subscribedAt`.
  public var lowerBound: Date {
    max(baseline, now.addingTimeInterval(-Self.length))
  }
}

/// Unstarted, unfinished, unarchived current episodes published inside a `RecentEpisodeWindow`,
/// per show. A missing key is unavailable; a known zero is present.
public struct RecentEpisodeCounts: Sendable, Equatable {
  public var counts: [String: Int]
  /// The earliest instant a count can change without a database write: a counted episode ageing
  /// out, or a future-dated one arriving. Nil when no such instant exists.
  public var nextBoundary: Date?

  public init(counts: [String: Int] = [:], nextBoundary: Date? = nil) {
    self.counts = counts
    self.nextBoundary = nextBoundary
  }

  /// A show's oldest counted release changes the count when it ages out; its earliest
  /// future-dated one, when it arrives.
  mutating func includeBoundaries(oldest: Date?, upcoming: Date?) {
    if let oldest { include(oldest.addingTimeInterval(RecentEpisodeWindow.length)) }
    if let upcoming { include(upcoming) }
  }

  /// Keys from separate sources never collide: followed shows carry `PodcastSourceIdentity`'s
  /// reserved prefix, and server item ids never do.
  mutating func merge(_ other: RecentEpisodeCounts) {
    counts.merge(other.counts) { current, _ in current }
    if let boundary = other.nextBoundary { include(boundary) }
  }

  private mutating func include(_ boundary: Date) {
    nextBoundary = min(nextBoundary ?? boundary, boundary)
  }
}

/// Per-show release counts for the shows grids' episode badges. Full unplayed and in-progress
/// totals for List stay on `NativePodcastShowsReading.observeLibraryActivity()`.
public protocol PodcastShowActivityReading: Sendable {
  func observeRecentUnplayedEpisodes(in window: RecentEpisodeWindow) -> AsyncStream<RecentEpisodeCounts>
}

extension PodcastShowActivityReading {
  public func observeRecentUnplayedEpisodes(in window: RecentEpisodeWindow) -> AsyncStream<RecentEpisodeCounts> {
    AsyncStream { $0.finish() }
  }
}

/// Reads nothing: no badge source is composed.
public struct NoOpPodcastShowActivityReading: PodcastShowActivityReading {
  public init() {}
}
