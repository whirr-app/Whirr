import DesignSystem
import SwiftUI

/// Where the queue's rows sit, so the Next card and the plain rows under it share one column.
extension ListeningQueueSheetPresentation {
  /// How far the Next card stands in from the list's edge.
  static let nextCardInset: CGFloat = WhirrSpacing.small

  /// A plain row's content starts where the card's does, at the card's inset plus its inner
  /// padding, so covers and drag handles line up down the queue. The row pads itself vertically.
  static var laterRowInsets: EdgeInsets {
    let horizontal = nextCardInset + EditorialCardListRowModifier.contentPadding
    return EdgeInsets(top: 0, leading: horizontal, bottom: 0, trailing: horizontal)
  }

  /// The last row draws no rule beneath it: a divider separates rows, it does not close the list.
  static func showsSeparatorBelow(position: Int, total: Int) -> Bool {
    position < total - 1
  }
}
