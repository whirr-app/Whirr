/// Which arrangement of the Podcasts root a preference describes. The connected Podcasts tab and
/// the podcasts-only Home each have their own stored order and hidden set, their own case set and
/// their own default order, so a listener who later connects a server keeps both independently.
public enum PodcastsRootSectionScope: Sendable, Equatable, Hashable, CaseIterable {
  case connected
  case podcastsOnly

  /// The order a scope shows when nothing is stored, and the only cases it may ever show. The
  /// podcasts-only Home has no Up Next: the mode gives the queue its own tab.
  public var defaultOrder: [PodcastsRootSection] {
    switch self {
    case .connected:
      [
        .upNext, .continueListening, .recentlyFinished, .latestEpisodes, .smartLists, .savedForLater,
        .yourShows,
      ]
    case .podcastsOnly:
      [.continueListening, .latestEpisodes, .smartLists, .recentlyFinished, .savedForLater, .yourShows]
    }
  }

  /// Sections a scope hides until the listener shows them. The podcasts-only Home leaves the
  /// collection to its Library tab, so its two collection previews start off.
  public var defaultHidden: Set<PodcastsRootSection> {
    switch self {
    case .connected: []
    case .podcastsOnly: [.savedForLater, .yourShows]
    }
  }

  /// The default order before `defaultOrder` last changed. A listener who stored only a hidden
  /// set saw this order, so `PodcastsRootSectionPreferences` keeps it for them. It predates Recently
  /// Finished, which the resolver appends after it, below everything they already had.
  public var legacyDefaultOrder: [PodcastsRootSection] {
    switch self {
    // Before Saved for Later joined. A listener with any stored value gains it last, below
    // everything they already had.
    case .connected:
      [.upNext, .continueListening, .recentlyFinished, .latestEpisodes, .smartLists, .yourShows]
    case .podcastsOnly:
      [.latestEpisodes, .continueListening, .savedForLater, .yourShows, .smartLists]
    }
  }

  public func contains(_ section: PodcastsRootSection) -> Bool {
    defaultOrder.contains(section)
  }

  public var orderStorageKey: String {
    switch self {
    case .connected: "podcasts.sectionOrder"
    case .podcastsOnly: "podcastsOnly.sectionOrder"
    }
  }

  public var visibilityStorageKey: String {
    switch self {
    case .connected: "podcasts.hiddenSections"
    case .podcastsOnly: "podcastsOnly.sectionVisibility"
    }
  }
}
