/// The Home section whose disclosure heading expands into a pushed list.
///
/// A stored order from an earlier release appends missing sections in this
/// order (`HomeSectionOrder`).
public enum HomeMoreSection: String, Sendable, Equatable, Hashable, CaseIterable {
  /// Rows rather than a shelf, the Podcasts tab's Up Next; its heading raises the queue sheet.
  /// First, so it leads Home for anyone who has not dragged their sections.
  case upNext
  case continueListening
  case continueReading
  case recentlyFinished
  case continueSeries
  case newEpisodes
  case recentlyAdded
  case downloaded
  case savedForLater
  /// A card rather than a shelf; its heading opens the Stats screen, not a list.
  case listeningStats
  /// Rows rather than a shelf; its heading opens the Smart Lists screen, and a row its list.
  case smartLists

  public var showsProgress: Bool { self == .continueListening || self == .continueReading }
}
