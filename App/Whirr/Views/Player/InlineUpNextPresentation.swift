import CoreGraphics
import DesignSystem

/// Where Up Next appears and how the expanded player makes room for it.
nonisolated enum InlineUpNextPresentation {
  nonisolated enum Placement: Equatable, Sendable {
    case inline
    case sheet
  }

  /// Short windows and accessibility text need the sheet's independent scrolling space.
  static func placement(
    widthClass: ExpandedPlayerLayoutPresentation.WidthClass,
    isCompactHeight: Bool,
    isAccessibilitySize: Bool, pageHeight: CGFloat? = nil
  ) -> Placement {
    guard !isCompactHeight, !isAccessibilitySize else { return .sheet }
    if widthClass == .regular, let pageHeight,
      pageHeight < ExpandedPlayerLayoutPresentation.shortRegularPageMaximumHeight
    {
      return .sheet
    }
    return .inline
  }

  /// The page keeps one flag. Narrowing it by placement means a rotation while the queue is open
  /// hands it from one presentation to the other rather than showing both or neither.
  static func isSheetPresented(isShowingUpNext: Bool, placement: Placement) -> Bool {
    isShowingUpNext && placement == .sheet
  }

  static func isInlineShown(isShowingUpNext: Bool, placement: Placement) -> Bool {
    isShowingUpNext && placement == .inline
  }

  /// Inline, the quick action is the queue's only close control, so it toggles.
  static func toggle(_ isShowingUpNext: inout Bool) {
    isShowingUpNext.toggle()
  }

  /// Closing hides the inline queue rather than removing it. Building its `List` on every open
  /// cost a stall at the tap, and with a hardware keyboard the page's focus map, rebuilt after each
  /// toggle, landed during the slide; a new collection view is the likely trigger. It waits for the first
  /// open, so a listener who never opens it never pays for it, and leaves with the inline
  /// placement, since the sheet shows the same model.
  /// Invisible, but above zero so SwiftUI keeps the closed queue's views in the hierarchy.
  static let hiddenQueueMaskOpacity = 0.001

  static func keepsInlineQueueMounted(
    _ wasMounted: Bool, _ isShown: Bool, _ placement: Placement
  ) -> Bool {
    placement == .inline && (wasMounted || isShown)
  }

  /// Where the inline queue sits in the upper region when shown, whether or not it is shown now.
  /// The queue is held at this frame while hidden so opening it never resizes its `List`, which
  /// would re-measure every row. Beside a wide player column it takes the rest of the centred pair;
  /// otherwise it fills the region under the header.
  static func queueFrame(region: CGSize, page: CGSize, regular: Bool, header: Header) -> CGRect {
    if let column = playerColumn(page: page, regular: regular) {
      let pair = column / playerShare + columnGap
      return CGRect(
        x: (region.width - pair) / 2 + column + columnGap, y: 0,
        width: pair - column - columnGap, height: region.height)
    }
    let width = min(region.width, ExpandedPlayerLayoutPresentation.regularColumnMaximum)
    return CGRect(
      x: (region.width - width) / 2, y: header.height,
      width: width, height: max(0, region.height - header.height))
  }

  /// The sheet covers the page, so the page holds its committed identity until the sheet has gone.
  /// Inline, the page is visible and live and must follow playback as the queue advances.
  static func freezesCommittedIdentity(_ placement: Placement) -> Bool {
    placement == .sheet
  }

  // MARK: - Header geometry

  nonisolated struct Header: Equatable, Sendable {
    let artworkSize: CGFloat
    let artworkToTitleSpacing: CGFloat
    let verticalPadding: CGFloat

    var height: CGFloat { artworkSize + verticalPadding * 2 }
  }

  static let header = Header(
    artworkSize: 64,
    artworkToTitleSpacing: WhirrSpacing.medium,
    verticalPadding: WhirrSpacing.small)

  static let tabletHeader = Header(
    artworkSize: 88, artworkToTitleSpacing: WhirrSpacing.medium, verticalPadding: WhirrSpacing.small)

  static let columnGap: CGFloat = 40
  static let playerShare: CGFloat = 0.4

  /// The same centred region holds both columns, leaving the transport on its usual axis.
  static func playerColumn(page: CGSize, regular: Bool) -> CGFloat? {
    guard regular, page.width >= 1000, page.width > page.height else { return nil }
    let available = min(page.width - 96, 1200) - columnGap
    return available * playerShare
  }

  /// Precompose the highlight so Reduce Transparency and the normal card have identical ink.
  static func cardFill(background: WhirrRGBColor, light: Bool) -> WhirrRGBColor {
    let fraction = light ? (background.relativeLuminance > 0.8 ? -0.06 : 0.18) : 0.10
    func blend(_ component: Double) -> Double {
      fraction < 0 ? component * (1 + fraction) : component + (1 - component) * fraction
    }
    return WhirrRGBColor(blend(background.red), blend(background.green), blend(background.blue))
  }

  /// The height over which the queue's last rows fade out above the scrubber.
  static let queueBottomFadeHeight: CGFloat = 28

  /// The full page's cover radius, scaled down for a thumbnail so its corners keep the same
  /// proportion instead of rounding the thumbnail into a blob.
  static func artworkCornerRadius(coverSize: CGFloat) -> CGFloat {
    min(pageArtworkCornerRadius, max(6, coverSize * 0.14))
  }

  static let pageArtworkCornerRadius: CGFloat = 18

  static let hideLabel = "Hide Up Next"
  static let hideHint = "Returns to the cover and title."
}
