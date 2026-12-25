/// The sections of the Podcasts root's All layout.
///
/// Declaration order is only the stable serialisation order; what a reader sees is the scope's
/// `defaultOrder` (`PodcastsRootSectionScope`). `PodcastsRootSectionOrder` appends any case of the
/// scope that a stored preference omits, so a case added later shows on every device that has
/// already stored an order. `savedForLater` belongs to the podcasts-only scope alone: the connected
/// app has it on Home, and its stored order must never gain it. `upNext` is in both scopes.
public enum PodcastsRootSection: String, Sendable, Equatable, Hashable, CaseIterable {
  case continueListening
  case latestEpisodes
  case smartLists
  case yourShows
  case upNext
  case savedForLater
  case recentlyFinished
}
