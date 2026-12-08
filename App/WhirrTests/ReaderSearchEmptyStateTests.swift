import AppModel
import Testing

@testable import Whirr

@Suite("Reader search empty state")
struct ReaderSearchEmptyStateTests {
  @Test("nothing typed prompts, whitespace counts as nothing")
  func nothingTypedPrompts() {
    #expect(ReaderSearchEmptyState.resolve(query: "  ", isSearching: false, failed: false) == .prompt)
  }

  @Test("a search in flight with no hits yet is a spinner, not bare text")
  func searchingShowsProgress() {
    #expect(ReaderSearchEmptyState.resolve(query: "whale", isSearching: true, failed: false) == .searching)
  }

  @Test("a finished search with no hits says so, and a failure wins over everything")
  func noMatchesAndFailure() {
    #expect(ReaderSearchEmptyState.resolve(query: "whale", isSearching: false, failed: false) == .noMatches)
    #expect(ReaderSearchEmptyState.resolve(query: "", isSearching: true, failed: true) == .failed)
  }

  @Test("each settled state has an icon and a title as well as its message")
  func settledStatesAreFullLayouts() {
    for state in [ReaderSearchEmptyState.prompt, .noMatches, .failed] {
      #expect(state.systemImage != nil)
      #expect(state.title != nil)
    }
    #expect(ReaderSearchEmptyState.noMatches.message == ReaderCopy.searchNoMatches)
    #expect(ReaderSearchEmptyState.failed.message == ReaderCopy.searchFailed)
  }
}
