extension PodcastShowModel {
  /// Archived episodes the current chip and season would show if archives were visible. Drives
  /// the show's archived line, which stays while archives are shown so it can offer to hide them.
  /// The search query is ignored: a query already reveals matching archives on its own.
  public var archivedCount: Int {
    let filter = self.filter
    let season = selectedSeason
    // Season selection becomes available only after the full observation arrives.
    if let counts = prefixArchiveCounts, season == nil {
      return switch filter {
      case .all: counts.total
      case .played: counts.played
      case .unplayed: counts.total - counts.played
      case .downloaded: counts.downloaded
      }
    }
    return episodes.reduce(0) { count, episode in
      episode.isArchived && Self.includes(episode, in: filter, season: season) ? count + 1 : count
    }
  }
}

extension PodcastShowListCopy {
  public static func archivedCount(_ count: Int) -> String { "\(count) archived" }

  public static func archivedToggle(isShowing: Bool) -> String {
    isShowing ? "Hide Archived" : "Show Archived"
  }
}
