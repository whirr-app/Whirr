import AppModel
import Foundation
import Testing

@testable import Whirr

/// The connected Search's Include Podcast Directory checkbox: where it shows, what the library
/// half says beside it, and the two-row directory groups.
@Suite("Search podcast directory presentation")
struct SearchViewPresentationDirectoryTests {
  private static let results = SearchModel.State.results(sections: [], completeness: .complete)
  private static let close = SearchModel.State.closeMatches(sections: [], completeness: .complete)

  @Test("the checkbox shows in every library state a typed term reaches, including zero matches")
  func checkboxShowsInSearchingEmptyUnreachableAndResultStates() {
    for state in [SearchModel.State.searching, .empty, .emptyUnreachable, Self.results, Self.close] {
      #expect(
        SearchViewPresentation.directoryTerm(for: state, query: "Mars", isAvailable: true)
          == "Mars")
    }
  }

  @Test("no checkbox while idle, below two characters, for a link, or with native subscriptions off")
  func checkboxHiddenElsewhere() {
    for state in [SearchModel.State.idle, .queryTooShort, .link] {
      #expect(
        SearchViewPresentation.directoryTerm(for: state, query: "Mars", isAvailable: true) == nil)
    }
    #expect(
      SearchViewPresentation.directoryTerm(for: .searching, query: "Mars", isAvailable: false)
        == nil)
    #expect(
      SearchViewPresentation.directoryTerm(
        for: .searching, query: "Node.js/Express", isAvailable: true) == nil)
  }

  @Test("the library's own status becomes a row: searching, held, empty and unreachable")
  func libraryStatusRows() {
    #expect(
      SearchViewPresentation.libraryStatus(
        for: .searching, hasShownResults: false, isHeld: false, filtersActive: false) == .searching)
    #expect(
      SearchViewPresentation.libraryStatus(
        for: .searching, hasShownResults: true, isHeld: true, filtersActive: false) == .searching)
    #expect(
      SearchViewPresentation.libraryStatus(
        for: .empty, hasShownResults: false, isHeld: false, filtersActive: true)
        == .empty(filtersActive: true))
    #expect(
      SearchViewPresentation.libraryStatus(
        for: .emptyUnreachable, hasShownResults: false, isHeld: false, filtersActive: false)
        == .unreachable)
    #expect(
      SearchViewPresentation.libraryStatus(
        for: Self.results, hasShownResults: true, isHeld: false, filtersActive: false) == nil)
  }

  @Test("each group shows two rows until Show all, which reveals the page already returned")
  func groupsCollapseToTwoRows() {
    let collapsed = SearchViewPresentation.directoryRows([1, 2, 3, 4], isExpanded: false)
    #expect(collapsed.rows == [1, 2])
    #expect(collapsed.hasMore)
    let expanded = SearchViewPresentation.directoryRows([1, 2, 3, 4], isExpanded: true)
    #expect(expanded.rows == [1, 2, 3, 4])
    #expect(expanded.hasMore == false)
    let short = SearchViewPresentation.directoryRows([1, 2], isExpanded: false)
    #expect(short.rows == [1, 2])
    #expect(short.hasMore == false)
  }

  @Test("the jump shows only when library rows push the directory down")
  func jumpNeedsLibraryRowsAbove() {
    #expect(SearchViewPresentation.showsDirectoryJump(hasLibraryRows: true, hasDirectoryRows: true))
    #expect(
      SearchViewPresentation.showsDirectoryJump(hasLibraryRows: false, hasDirectoryRows: true)
        == false)
    #expect(
      SearchViewPresentation.showsDirectoryJump(hasLibraryRows: true, hasDirectoryRows: false)
        == false)
  }

  @Test("a failed group names itself beside its Retry")
  func failedGroupsAreNamed() {
    #expect(
      SearchViewPresentation.failedDirectoryGroups(showsFailed: true, episodesFailed: true)
        == "Directory shows and episodes didn’t load.")
    #expect(
      SearchViewPresentation.failedDirectoryGroups(showsFailed: false, episodesFailed: true)
        == "Directory episodes didn’t load.")
  }
}
