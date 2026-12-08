import Testing

@testable import Whirr

/// The Library's side of the offline prompt: which browse modes can show it, and the identifiers
/// UI automation finds it by. The model's own conditions are covered in Core.
@MainActor
@Suite("Library offline prompt presentation", .timeLimit(.minutes(1)))
struct LibraryOfflinePromptPresentationTests {

  @Test("Collections ignores Downloaded, so it never shows the prompt")
  func collectionsHidesThePrompt() {
    #expect(Self.visible(mode: .collections) == false)
  }

  @Test(
    "every browse mode but Collections shows an offered prompt",
    arguments: LibraryBrowsePresentation.Mode.allCases)
  func everyModeButCollectionsShows(mode: LibraryBrowsePresentation.Mode) {
    #expect(Self.visible(mode: mode) == (mode != .collections))
  }

  @Test("the model's offer, selection and download presence still apply")
  func screenConditionsStillApply() {
    #expect(Self.visible(mode: .titles, isSelecting: true) == false)
    #expect(Self.visible(mode: .titles, hasCompletedDownload: nil) == false)
    #expect(Self.visible(mode: .titles, isOffered: false) == false)
  }

  @Test("the prompt's identifiers are stable and distinct")
  func accessibilityIdentifiersAreStable() {
    #expect(LibraryAccessibilityID.offlinePrompt == "library.offlinePrompt")
    #expect(
      LibraryAccessibilityID.offlinePromptShowDownloaded == "library.offlinePrompt.showDownloaded")
    #expect(LibraryAccessibilityID.offlinePromptDismiss == "library.offlinePrompt.dismiss")
  }

  private static func visible(
    mode: LibraryBrowsePresentation.Mode,
    isOffered: Bool = true,
    isSelecting: Bool = false,
    hasCompletedDownload: Bool? = true
  ) -> Bool {
    LibraryOfflinePrompt.isVisible(
      isOffered: isOffered, mode: mode, isSelecting: isSelecting,
      hasCompletedDownload: hasCompletedDownload)
  }
}
