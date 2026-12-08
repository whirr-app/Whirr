import AppModel
import Persistence
import Testing

@testable import Whirr

/// Item detail crossfades between loading, not-found and the loaded page, and never within it.
@Suite("Item detail state transitions")
struct ItemDetailStateTransitionTests {

  @Test("each of the model's states has its own phase")
  func statesMapToPhases() {
    #expect(ItemDetailViewPresentation.contentPhase(for: .loading) == .loading)
    #expect(ItemDetailViewPresentation.contentPhase(for: .notFound) == .notFound)
  }

  @Test("an item's own updates stay in one phase, so the loaded page is not rebuilt by a sync")
  func loadedItemUpdatesShareAPhase() {
    let before = ItemSummary.fixture(serverItemId: "book-1", title: "Gilead")
    let after = ItemSummary.fixture(serverItemId: "book-1", title: "Gilead (Revised)")
    #expect(ItemDetailViewPresentation.contentPhase(for: .loaded(before)) == .loaded)
    #expect(
      ItemDetailViewPresentation.contentPhase(for: .loaded(before))
        == ItemDetailViewPresentation.contentPhase(for: .loaded(after)))
  }
}
