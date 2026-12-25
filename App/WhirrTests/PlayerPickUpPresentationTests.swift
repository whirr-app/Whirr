import Testing

@testable import Whirr

/// The player's Read from Here and Read Along show for any book with a readable eBook, whatever
/// is downloaded.
@Suite("Player pick-up actions")
struct PlayerPickUpPresentationTests {
  @Test("a book with a readable eBook offers the actions without any download")
  func aReadableBookOffers() {
    #expect(
      PlayerPickUpPresentation.offersReadActions(
        episodeID: nil, playerItemID: "b", loadedItemID: "b", hasReadableEbook: true))
  }

  @Test("an episode, a book without an eBook, or a stale item detail offers nothing")
  func otherwiseNothing() {
    #expect(
      PlayerPickUpPresentation.offersReadActions(
        episodeID: "e", playerItemID: "b", loadedItemID: "b", hasReadableEbook: true) == false)
    #expect(
      PlayerPickUpPresentation.offersReadActions(
        episodeID: nil, playerItemID: "b", loadedItemID: "b", hasReadableEbook: false) == false)
    #expect(
      PlayerPickUpPresentation.offersReadActions(
        episodeID: nil, playerItemID: "b", loadedItemID: "other", hasReadableEbook: true) == false)
  }
}
