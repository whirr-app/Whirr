import Testing

@testable import Whirr

/// How the Stats screen moves between loading, its figures, and its two empty answers.
@Suite("Listening stats state transitions")
struct ListeningStatsStateTransitionTests {
  private typealias Presentation = ListeningStatsScreenPresentation

  @Test("a summary in hand shows the figures, even mid-refresh or stale")
  func summaryShowsFigures() {
    #expect(
      Presentation.contentPhase(hasSummary: true, isRefreshing: true, hasRefreshed: true, isStale: true)
        == .figures)
  }

  @Test("before the first fetch settles the screen is loading")
  func loadingUntilFirstFetchSettles() {
    #expect(
      Presentation.contentPhase(hasSummary: false, isRefreshing: false, hasRefreshed: false, isStale: false)
        == .loading)
    #expect(
      Presentation.contentPhase(hasSummary: false, isRefreshing: true, hasRefreshed: true, isStale: false)
        == .loading)
  }

  @Test("a settled empty answer and a failed fetch are different states")
  func emptyAndUnavailableDiffer() {
    #expect(
      Presentation.contentPhase(hasSummary: false, isRefreshing: false, hasRefreshed: true, isStale: false)
        == .empty)
    #expect(
      Presentation.contentPhase(hasSummary: false, isRefreshing: false, hasRefreshed: true, isStale: true)
        == .unavailable)
  }

  @Test("neither empty state reuses the screen title or the generic chart glyph")
  func emptyStatesAreSpecific() throws {
    let empty = try #require(Presentation.emptyState(for: .empty))
    let unavailable = try #require(Presentation.emptyState(for: .unavailable))
    for state in [empty, unavailable] {
      #expect(state.title != "Listening Stats")
      #expect(state.systemImage != "chart.bar")
    }
    #expect(unavailable.message.localizedCaseInsensitiveContains("pull") == false)
    #expect(Presentation.emptyState(for: .loading) == nil)
    #expect(Presentation.emptyState(for: .figures) == nil)
  }
}
