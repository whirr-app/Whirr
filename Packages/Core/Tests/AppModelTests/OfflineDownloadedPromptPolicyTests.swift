import Testing

@testable import AppModel

/// The view-side conditions on the offline prompt: the model says whether it is offered; the
/// screen withholds it in Collections, during selection, and when nothing is downloaded.
@Suite struct OfflineDownloadedPromptPolicyTests {

  @Test("an offered prompt shows in Titles, Authors and Series with a completed download")
  func offeredPromptShows() {
    #expect(Self.visible())
  }

  @Test("a prompt the model does not offer never shows")
  func notOfferedNeverShows() {
    #expect(Self.visible(isOffered: false) == false)
  }

  @Test("Collections ignores Downloaded, so the prompt is withheld there")
  func collectionsModeHides() {
    #expect(Self.visible(appliesCategoriesOnly: true) == false)
  }

  @Test("selection owns the top of the list")
  func selectingHides() {
    #expect(Self.visible(isSelecting: true) == false)
  }

  @Test("no completed download: the offer would lead to an empty list")
  func noCompletedDownloadHides() {
    #expect(Self.visible(hasCompletedDownload: false) == false)
  }

  @Test("download presence not yet resolved shows nothing")
  func unresolvedDownloadPresenceDoesNotShow() {
    #expect(Self.visible(hasCompletedDownload: nil) == false)
  }

  @Test("the copy names the state plainly, with no dot separator")
  func copyHasNoDotSeparator() {
    #expect(OfflineDownloadedPromptCopy.message == "You're offline")
    #expect(OfflineDownloadedPromptCopy.actionTitle == "Show Downloaded")
    #expect(OfflineDownloadedPromptCopy.message.contains("·") == false)
  }

  private static func visible(
    isOffered: Bool = true,
    appliesCategoriesOnly: Bool = false,
    isSelecting: Bool = false,
    hasCompletedDownload: Bool? = true
  ) -> Bool {
    OfflineDownloadedPromptPolicy.isVisible(
      isOffered: isOffered, appliesCategoriesOnly: appliesCategoriesOnly,
      isSelecting: isSelecting, hasCompletedDownload: hasCompletedDownload)
  }
}
