import SwiftUI
import Testing

@testable import DesignSystem

@Suite("Item list row")
@MainActor
struct ItemListRowTests {

  @Test("title and subtitle are separate rows so badges do not compete for title width")
  func titleAndSubtitleAreSeparateRows() {
    let row = ItemListRow(title: "The Heiress of Linn Hagh", author: "Karen Charlton") {
      Color.clear
    } progress: {
      Image(systemName: "checkmark.circle.fill")
        .frame(width: RowBadgeStyle.iconSlotSize, height: RowBadgeStyle.iconSlotSize)
    }

    #expect(subtitleHStackCount(in: row) == 1)
    #expect(layoutTypeName(in: row).contains("_FlexFrameLayout"))
    #expect(row.author == "Karen Charlton")
    #expect(RowBadgeStyle.iconSlotSize <= WhirrMetric.minimumTouchTarget)
  }

  @Test("a taller status glyph does not move the subtitle away from the title")
  func statusGlyphKeepsSubtitleTopAligned() {
    let row = ItemListRow(title: "Catching Fire", author: "Suzanne Collins") {
      Color.clear
    } progress: {
      Image(systemName: "checkmark.circle.fill")
        .frame(width: RowBadgeStyle.iconSlotSize, height: RowBadgeStyle.iconSlotSize)
    }

    #expect(row.subtitleStatusAlignment == .top)
  }

  @Test("a stepped row's status glyph takes no height, so it centres on the caption")
  func steppedRowCentresStatusGlyph() {
    let row = ItemListRow(title: "Catching Fire", author: "Suzanne Collins", metrics: .thumbnail) {
      Color.clear
    } progress: {
      EmptyView()
    }

    #expect(row.subtitleStatusAlignment == .center)
  }

  @Test("subtitle row keeps badges when author is absent")
  func subtitleRowKeepsBadgesWithoutAuthor() {
    let row = ItemListRow(title: "Untitled", author: nil) {
      Color.clear
    } progress: {
      Image(systemName: "arrow.down.circle.fill")
        .frame(width: RowBadgeStyle.iconSlotSize, height: RowBadgeStyle.iconSlotSize)
    }

    #expect(subtitleHStackCount(in: row) == 1)
    #expect(row.author == nil)
  }

  @Test("the standard metrics keep search's touch-target slot and padding")
  func standardMetricsKeepTodaysLayout() {
    let row = ItemListRow(title: "Dune", author: "Frank Herbert") {
      Color.clear
    } progress: {
      EmptyView()
    }

    #expect(row.metrics == .standard)
    #expect(ItemListRowMetrics.standard.coverSize == WhirrMetric.minimumTouchTarget)
    #expect(ItemListRowMetrics.standard.verticalPadding == WhirrSpacing.xSmall)
    #expect(ItemListRowMetrics.standard.titleLineLimit == nil)
    #expect(ItemListRowMetrics.standard.authorLineLimit == nil)
    #expect(ItemListRowMetrics.standard.steppedTextHeight == nil)
  }

  /// Library's Apple Music-style row: the cover nearly fills it, and the only vertical space is
  /// the fixed list inset, so a one-line row is the cover plus 12 points. A long title steps down
  /// a size instead of growing the row, so the title has no line limit of its own.
  @Test("the thumbnail metrics draw the one thumbnail size in a tight row")
  func thumbnailMetricsAreTight() {
    let metrics = ItemListRowMetrics.thumbnail

    #expect(metrics.coverSize == WhirrMetric.thumbnailCoverSize)
    #expect(metrics.verticalPadding == 0)
    #expect(metrics.titleLineLimit == nil)
    #expect(metrics.authorLineLimit == 1)
    #expect(metrics.steppedTextHeight == metrics.coverSize + 4)
    #expect(metrics.coverSize + 2 * ItemListRowMetrics.listVerticalInset == 68)
  }

  private func layoutTypeName<Cover: View, Progress: View>(in row: ItemListRow<Cover, Progress>) -> String {
    String(reflecting: type(of: row.body))
  }

  /// The text block alone: the stepped row repeats it for measurement, so counting over `body`
  /// would count each copy.
  private func subtitleHStackCount<Cover: View, Progress: View>(
    in row: ItemListRow<Cover, Progress>
  ) -> Int {
    let text = row.text(titleFont: WhirrTypeToken.headline.font, titleLineLimit: nil)
    return String(reflecting: type(of: text)).components(separatedBy: "HStack").count - 1
  }
}
