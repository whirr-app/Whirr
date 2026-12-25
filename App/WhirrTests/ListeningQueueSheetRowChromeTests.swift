import CoreGraphics
import DesignSystem
import Testing

@testable import Whirr

@Suite("Listening queue row chrome")
struct ListeningQueueSheetRowChromeTests {
  @Test("plain rows start in the Next card's content column")
  func plainRowsShareTheCardColumn() {
    let insets = ListeningQueueSheetPresentation.laterRowInsets
    let cardContentEdge: CGFloat =
      ListeningQueueSheetPresentation.nextCardInset + EditorialCardListRowModifier.contentPadding

    #expect(insets.leading == cardContentEdge)
    #expect(insets.trailing == cardContentEdge)
  }

  @Test("only the last row draws no divider beneath it")
  func lastRowHasNoDivider() {
    #expect(ListeningQueueSheetPresentation.showsSeparatorBelow(position: 0, total: 3))
    #expect(ListeningQueueSheetPresentation.showsSeparatorBelow(position: 1, total: 3))
    #expect(ListeningQueueSheetPresentation.showsSeparatorBelow(position: 2, total: 3) == false)
  }
}
