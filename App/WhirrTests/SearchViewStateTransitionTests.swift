import AppModel
import Testing

@testable import Whirr

/// How the search screen moves between its states: which phase each model state shows, and when
/// the last result set stays on screen while a new search runs.
@Suite("Search view state transitions")
struct SearchViewStateTransitionTests {

  @Test("a too-short query is a static hint, not the searching state")
  func queryTooShortIsAHint() {
    #expect(SearchViewPresentation.contentPhase(for: .queryTooShort, hasHeldResults: false) == .hint)
    #expect(SearchViewPresentation.contentPhase(for: .queryTooShort, hasHeldResults: true) == .hint)
  }

  @Test("a link in the field is a hint that drops any held results")
  func linkIsAHintAndDropsHeldResults() {
    #expect(SearchViewPresentation.contentPhase(for: .link, hasHeldResults: true) == .hint)
    #expect(SearchViewPresentation.keepsHeldResults(in: .link) == false)
    #expect(SearchViewPresentation.resultSet(for: .link, query: "https://example.com/rss") == nil)
  }

  @Test("searching with no earlier results shows the searching state")
  func searchingWithoutHeldResults() {
    #expect(SearchViewPresentation.contentPhase(for: .searching, hasHeldResults: false) == .searching)
  }

  @Test("searching over earlier results keeps the results phase, so the list is not rebuilt")
  func searchingOverHeldResults() {
    #expect(SearchViewPresentation.contentPhase(for: .searching, hasHeldResults: true) == .results)
  }

  @Test("exact and close-match sets share one phase, so swapping between them does not crossfade")
  func resultsAndCloseMatchesShareAPhase() {
    let results = SearchModel.State.results(sections: [], completeness: .complete)
    let close = SearchModel.State.closeMatches(sections: [], completeness: .complete)
    #expect(SearchViewPresentation.contentPhase(for: results, hasHeldResults: false) == .results)
    #expect(SearchViewPresentation.contentPhase(for: close, hasHeldResults: false) == .results)
  }

  @Test("each terminal state has its own phase")
  func terminalStatesAreDistinct() {
    #expect(SearchViewPresentation.contentPhase(for: .idle, hasHeldResults: true) == .idle)
    #expect(SearchViewPresentation.contentPhase(for: .empty, hasHeldResults: true) == .empty)
    #expect(
      SearchViewPresentation.contentPhase(for: .emptyUnreachable, hasHeldResults: true)
        == .unreachable)
  }

  @Test("held results survive only a search in flight or a fresh result set")
  func heldResultsLifetime() {
    #expect(SearchViewPresentation.keepsHeldResults(in: .searching))
    #expect(
      SearchViewPresentation.keepsHeldResults(
        in: .results(sections: [], completeness: .awaitingServer)))
    #expect(SearchViewPresentation.keepsHeldResults(in: .idle) == false)
    #expect(SearchViewPresentation.keepsHeldResults(in: .queryTooShort) == false)
    #expect(SearchViewPresentation.keepsHeldResults(in: .empty) == false)
    #expect(SearchViewPresentation.keepsHeldResults(in: .emptyUnreachable) == false)
  }

  @Test("the unreachable state uses an offline glyph, not the search glyph, and offers a retry")
  func unreachableStateLooksOffline() {
    #expect(SearchViewPresentation.serverUnreachableSystemImage != "magnifyingglass")
    #expect(SearchViewPresentation.serverUnreachableSystemImage == "wifi.exclamationmark")
    #expect(SearchViewPresentation.retryLabel.isEmpty == false)
  }

  @Test("held results are dimmed enough to read as stale but stay legible")
  func heldResultsDimming() {
    #expect(SearchViewPresentation.heldResultsOpacity > 0.3)
    #expect(SearchViewPresentation.heldResultsOpacity < 0.7)
  }
}

extension SearchViewStateTransitionTests {
  @Test("a running search shows the held set, dimmed, through the same list as fresh results")
  func searchingShowsHeldSetInTheResultList() throws {
    let held = SearchViewPresentation.ResultSet(sections: [], banner: "held")
    let shown = try #require(
      SearchViewPresentation.shownResults(for: .searching, query: "dune", held: held))
    #expect(shown.results == held)
    #expect(shown.isHeld)
  }

  @Test("a fresh result set wins over the held one and is not dimmed")
  func freshResultsAreNotHeld() throws {
    let held = SearchViewPresentation.ResultSet(sections: [], banner: "held")
    let shown = try #require(
      SearchViewPresentation.shownResults(
        for: .results(sections: [], completeness: .complete), query: "dune", held: held))
    #expect(shown.isHeld == false)
    #expect(shown.results.banner == nil)
  }

  @Test("close matches go through the result list too, with their caption")
  func closeMatchesUseTheResultList() throws {
    let shown = try #require(
      SearchViewPresentation.shownResults(
        for: .closeMatches(sections: [], completeness: .complete), query: "dune", held: nil))
    #expect(shown.isHeld == false)
    #expect(shown.results.banner?.contains("dune") == true)
  }

  @Test("no state outside a search keeps the list, held set or not")
  func statusStatesShowNoList() {
    let held = SearchViewPresentation.ResultSet(sections: [], banner: nil)
    for state: SearchModel.State in [.idle, .queryTooShort, .link, .empty, .emptyUnreachable] {
      #expect(SearchViewPresentation.shownResults(for: state, query: "dune", held: held) == nil)
    }
    #expect(SearchViewPresentation.shownResults(for: .searching, query: "dune", held: nil) == nil)
  }
}
