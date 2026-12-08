import DesignSystem
import SwiftUI
import Testing
import UIKit

/// The Library row's height with iOS fonts (`ItemListRowTests` pins the metrics on macOS). The
/// list adds `ItemListRowMetrics.listVerticalInset` above and below what is measured here, so a
/// one-line row is cover-bound at 56 + 12 = 68 points through the non-accessibility sizes.
///
/// Up to the default text size a title that would wrap steps down a size, so the row keeps the
/// cover's height; a title too long even for that, and any wrapping title at larger text, grows its
/// row rather than being cut off.
@MainActor
@Suite("Library thumbnail row height")
struct ItemListRowThumbnailHeightTests {
  private static let width: CGFloat = 370
  private static let twoLineTitle =
    "The Long Way to a Small, Angry Planet and Other Interstellar Travel Notes"
  private static let overlongTitle =
    "The Raj Quartet: The Jewel in the Crown, The Day of the Scorpion, The Towers of Silence "
    + "& A Division of the Spoils"

  @Test("a one-line row is the cover's height at default text")
  func oneLineRowIsCoverBound() {
    #expect(height(of: row(), size: .large) == WhirrMetric.thumbnailCoverSize)
  }

  @Test(
    "a one-line row stays within 4 points of the cover through the standard text sizes",
    arguments: [DynamicTypeSize.xSmall, .large, .xLarge, .xxLarge, .xxxLarge])
  func oneLineRowStaysTight(size: DynamicTypeSize) {
    let measured = height(of: row(), size: size)
    #expect(measured >= WhirrMetric.thumbnailCoverSize)
    #expect(measured <= WhirrMetric.thumbnailCoverSize + 4, "\(measured) at \(size)")
  }

  @Test(
    "a title that would wrap keeps the one-line row height up to the default text size",
    arguments: [DynamicTypeSize.xSmall, .large])
  func wrappingTitleKeepsTheRowHeight(size: DynamicTypeSize) {
    let short = height(of: row(), size: size)
    let long = height(of: row(title: Self.twoLineTitle), size: size)
    #expect(short == WhirrMetric.thumbnailCoverSize, "\(short) at \(size)")
    #expect(long == short, "\(long) vs \(short) at \(size)")
  }

  @Test(
    "a title too long for the stepped-down size grows its row instead of being cut off",
    arguments: [DynamicTypeSize.large, .accessibility3])
  func overlongTitleGrowsTheRow(size: DynamicTypeSize) {
    let twoLines = height(of: row(title: "Two\nLines"), size: size)
    let overlong = height(of: row(title: Self.overlongTitle), size: size)
    #expect(overlong > twoLines, "\(overlong) vs \(twoLines) at \(size)")
  }

  @Test(
    "at larger text a wrapping title grows its row",
    arguments: [DynamicTypeSize.xxxLarge, .accessibility1, .accessibility3])
  func largerTextGrowsTheRow(size: DynamicTypeSize) {
    let short = height(of: row(), size: size)
    let long = height(of: row(title: Self.twoLineTitle), size: size)
    #expect(long > short, "\(long) vs \(short) at \(size)")
  }

  @Test("a status glyph does not change a stepped row's height")
  func statusGlyphKeepsTheHeight() {
    let plain = height(of: row(title: Self.twoLineTitle, badged: false), size: .large)
    let badged = height(of: row(title: Self.twoLineTitle), size: .large)
    #expect(plain == badged)
  }

  @Test("search's standard row keeps today's padding around its smaller slot")
  func standardRowKeepsItsPadding() {
    let standard = height(of: row(metrics: .standard), size: .large)
    #expect(standard >= WhirrMetric.minimumTouchTarget + 2 * WhirrSpacing.xSmall)
  }

  private func height(of view: some View, size: DynamicTypeSize) -> CGFloat {
    let host = UIHostingController(
      rootView: view.frame(width: Self.width).environment(\.dynamicTypeSize, size))
    return host.sizeThatFits(in: CGSize(width: Self.width, height: .greatestFiniteMagnitude)).height
  }

  @ViewBuilder
  private func row(
    title: String = "Dune", metrics: ItemListRowMetrics = .thumbnail, badged: Bool = true
  ) -> some View {
    if badged {
      ItemListRow(title: title, author: "Frank Herbert", metrics: metrics) {
        Color.gray
      } progress: {
        Image(systemName: "checkmark.circle.fill")
          .frame(width: RowBadgeStyle.iconSlotSize, height: RowBadgeStyle.iconSlotSize)
      }
    } else {
      ItemListRow(title: title, author: "Frank Herbert", metrics: metrics) {
        Color.gray
      } progress: {
        EmptyView()
      }
    }
  }
}
