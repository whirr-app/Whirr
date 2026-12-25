import AppModel
import Foundation

/// The connected Search's Include Podcast Directory checkbox and the Apple rows it adds. Each tick
/// covers one query: the checkbox reads ticked only while the directory's term is this query's.
extension SearchViewPresentation {
  static let includeDirectoryLabel = "Include Podcast Directory"
  static let includeDirectoryDisclosure = "Sends this search to Apple."
  static let includedDirectoryDisclosure = "Apple · This search only"
  static let jumpToDirectoryLabel = "Jump to Podcast Directory"
  static let directoryShowsTitle = "Podcast Directory"
  static let directoryEpisodesTitle = "Directory Episodes"
  static let showAllDirectoryShowsLabel = "Show all shows"
  static let showAllDirectoryEpisodesLabel = "Show all episodes"
  static let noLibraryMatchesMessage = "No matches in your library"
  static let noDirectoryMatchesMessage = "No directory matches"
  static let directoryFiltersNote = "Library filters don’t apply to Apple’s results."
  static let directoryResultsAnnouncement = "Podcast Directory results loaded"
  /// Rows each directory group shows before its Show all.
  static let collapsedDirectoryRowCount = 2

  /// The term the checkbox would send for this query, or `nil` where it is not offered: native
  /// subscriptions off, a hint or idle state, or text that is not a plain term.
  static func directoryTerm(
    for state: SearchModel.State, query: String, isAvailable: Bool
  ) -> String? {
    guard isAvailable else { return nil }
    switch state {
    case .searching, .results, .closeMatches, .empty, .emptyUnreachable:
      return AddFeedModel.connectedSearchDirectoryTerm(for: query)
    case .idle, .queryTooShort, .link:
      return nil
    }
  }

  /// What the library half of the list says when it has no rows to show, or is waiting on new
  /// ones. With the checkbox on screen these are rows in the one list, never a replacement for it.
  enum LibraryStatus: Equatable {
    case searching
    case empty(filtersActive: Bool)
    case unreachable
  }

  static func libraryStatus(
    for state: SearchModel.State, hasShownResults: Bool, isHeld: Bool, filtersActive: Bool
  ) -> LibraryStatus? {
    if isHeld { return .searching }
    guard hasShownResults == false else { return nil }
    return switch state {
    case .searching: .searching
    case .empty: .empty(filtersActive: filtersActive)
    case .emptyUnreachable: .unreachable
    case .idle, .queryTooShort, .link, .results, .closeMatches: nil
    }
  }

  /// A group's first rows, or all of them once expanded, and whether a Show all remains.
  static func directoryRows<Row>(_ rows: [Row], isExpanded: Bool) -> (rows: [Row], hasMore: Bool) {
    guard isExpanded == false, rows.count > collapsedDirectoryRowCount else { return (rows, false) }
    return (Array(rows.prefix(collapsedDirectoryRowCount)), true)
  }

  /// The jump helps only when library rows push the directory down the list.
  static func showsDirectoryJump(hasLibraryRows: Bool, hasDirectoryRows: Bool) -> Bool {
    hasLibraryRows && hasDirectoryRows
  }

  /// Names the groups that failed, for the directory's own Retry.
  static func failedDirectoryGroups(showsFailed: Bool, episodesFailed: Bool) -> String {
    switch (showsFailed, episodesFailed) {
    case (true, true): "Directory shows and episodes didn’t load."
    case (true, false): "Directory shows didn’t load."
    default: "Directory episodes didn’t load."
    }
  }
}
