import AppModel
import Foundation
import Testing

@testable import Whirr

/// The podcasts-only Up Next tab: what the queue draws differently when it is a tab's root, and
/// the Cleared panel's lifetime, which every style shares.
@Suite("Listening queue as the podcasts-only Up Next tab")
struct ListeningQueueSheetTabTests {
  private static let summary = ListeningQueueSheetPresentation.HeaderSummary(
    text: "2 items · 6 hr 26 min", accessibilityLabel: "2 items, 6 hours 26 minutes")

  @Test("only the tab draws the total as a row; the sheet and inline queue keep it in the title")
  func headerRowIsTabOnly() {
    #expect(ListeningQueueSheetPresentation.showsHeaderRow(style: .tab, summary: Self.summary))
    #expect(ListeningQueueSheetPresentation.showsHeaderRow(style: .tab, summary: nil) == false)
    for style in [ListeningQueueSheet.Style.sheet, .inline] {
      #expect(
        ListeningQueueSheetPresentation.showsHeaderRow(style: style, summary: Self.summary)
          == false, "\(style)")
    }
  }

  @Test("the empty tab names episodes only and offers Latest Episodes; the others are unchanged")
  func emptyCopyFollowsTheStyle() {
    #expect(
      ListeningQueueSheetPresentation.emptyMessage(style: .tab)
        == "Use Play Next or Add to Up Next from any episode.")
    #expect(ListeningQueueSheetPresentation.offersBrowseAction(style: .tab))
    #expect(ListeningQueueSheetPresentation.browseLatestLabel == "Browse Latest Episodes")
    for style in [ListeningQueueSheet.Style.sheet, .inline] {
      #expect(
        ListeningQueueSheetPresentation.emptyMessage(style: style)
          == ListeningQueueSheetPresentation.emptyMessage, "\(style)")
      #expect(ListeningQueueSheetPresentation.offersBrowseAction(style: style) == false)
    }
  }

  @Test("only the player's queue draws the symbol empty state")
  func symbolEmptyStateIsInlineOnly() {
    #expect(ListeningQueueSheetPresentation.usesSymbolEmptyState(style: .inline))
    for style in [ListeningQueueSheet.Style.sheet, .tab] {
      #expect(ListeningQueueSheetPresentation.usesSymbolEmptyState(style: style) == false, "\(style)")
    }
  }

  /// A tab is never dismissed, so without a timeout "Cleared" would stay up with an Undo that
  /// restores nothing once the model's window has closed.
  @Test("the Cleared panel lasts exactly as long as the model honours Undo")
  func clearedPanelMatchesTheUndoWindow() {
    #expect(
      ListeningQueueSheetPresentation.clearedPanelLifetime
        == .seconds(ListeningQueueModel.clearUndoLifetime))
  }
}
