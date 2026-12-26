import SwiftUI

/// The geometry of an `ItemListRow`: cover square, vertical padding inside the row, and how many
/// lines its title and author may take.
public struct ItemListRowMetrics: Equatable, Sendable {
  public var coverSize: CGFloat
  public var verticalPadding: CGFloat
  /// `nil` lets the line wrap freely.
  public var titleLineLimit: Int?
  public var authorLineLimit: Int?
  /// The text height a row holds before it grows. A title too long for that height at `headline`
  /// steps down to `stepDownTitleFont`, and the row grows only when even that does not fit.
  /// Rows that step down ignore `titleLineLimit`.
  /// `nil` never steps down: the text sets the row's height.
  public var steppedTextHeight: CGFloat?

  public init(
    coverSize: CGFloat, verticalPadding: CGFloat, titleLineLimit: Int?, authorLineLimit: Int?,
    steppedTextHeight: CGFloat? = nil
  ) {
    self.coverSize = coverSize
    self.verticalPadding = verticalPadding
    self.titleLineLimit = titleLineLimit
    self.authorLineLimit = authorLineLimit
    self.steppedTextHeight = steppedTextHeight
  }

  /// A step below `headline`, keeping its weight, as on Home's shelf cards.
  public static let stepDownTitleFont: Font = .subheadline.weight(.semibold)

  /// Search's rows and glyph rows: a touch-target-sized slot, padded inside the row.
  public static let standard = ItemListRowMetrics(
    coverSize: WhirrMetric.minimumTouchTarget, verticalPadding: WhirrSpacing.xSmall,
    titleLineLimit: nil, authorLineLimit: nil)

  /// Library's list rows: the thumbnail cover nearly fills the row. The row has no padding of its
  /// own; the list row's `listVerticalInset` above and below is the only space, and it is fixed
  /// rather than scaled so larger text grows the row by the text alone. A title that would wrap
  /// steps down a size so the row keeps the one-line height (the text may overhang the cover by 2
  /// points each side); one too long even for that grows the row at `headline`, never truncated.
  /// The author stops at one line.
  public static let thumbnail = ItemListRowMetrics(
    coverSize: WhirrMetric.thumbnailCoverSize, verticalPadding: 0,
    titleLineLimit: nil, authorLineLimit: 1,
    steppedTextHeight: WhirrMetric.thumbnailCoverSize + 4)

  /// The list-row inset above and below a `thumbnail` row, so a one-line row is the cover plus
  /// 12 points.
  public static let listVerticalInset: CGFloat = 6
}

/// A library item row: title/author text plus a caller-provided cover slot and progress
/// slot. Callers own the concrete cover/progress content; this type only lays them out.
public struct ItemListRow<Cover: View, Progress: View>: View {
  let title: String
  /// `nil` omits the author text, while an empty string still claims a line's height. Progress
  /// content shares that second line and remains visible even when the author is `nil`.
  let author: String?
  /// A state that needs words, on a line of its own under the author so that neither truncates the
  /// other. The row grows to hold it.
  let notice: String?
  let cover: Cover
  let progress: Progress
  let metrics: ItemListRowMetrics

  /// Status glyphs occupy a taller slot than the caption. Top alignment keeps adding or removing
  /// one from changing the caption's distance from the title. A stepped row's glyph takes no
  /// height, so it centres on the caption instead.
  var subtitleStatusAlignment: VerticalAlignment {
    metrics.steppedTextHeight == nil ? .top : .center
  }

  public init(
    title: String,
    author: String?,
    notice: String? = nil,
    metrics: ItemListRowMetrics = .standard,
    @ViewBuilder cover: () -> Cover,
    @ViewBuilder progress: () -> Progress
  ) {
    self.title = title
    self.author = author
    self.notice = notice
    self.metrics = metrics
    self.cover = cover()
    self.progress = progress()
  }

  @Environment(\.dynamicTypeSize) private var typeSize
  public var body: some View {
    HStack(spacing: WhirrSpacing.small) {
      cover
        .frame(width: metrics.coverSize, height: metrics.coverSize)

      Group {
        if let steppedTextHeight = metrics.steppedTextHeight {
          steppedText(height: steppedTextHeight)
        } else {
          text(titleFont: WhirrTypeToken.headline.font, titleLineLimit: metrics.titleLineLimit)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      // A list separator starts at the text, not the cover.
      .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }
    .padding(.vertical, metrics.verticalPadding)
  }

  /// Takes no height of its own while the stepped-down text fits `height`, so the cover sets the
  /// row; otherwise reserves the headline text's height and the row grows. The visible text is an
  /// overlay that picks the largest title font that fits whichever height that leaves.
  func steppedText(height: CGFloat) -> some View {
    // Measurement only, so without the status glyph: it takes no height in a stepped row, and
    // a hidden copy would still build and observe it.
    SteppedTextReservation(steppedHeight: height) {
      text(titleFont: ItemListRowMetrics.stepDownTitleFont, titleLineLimit: nil, showsProgress: false)
      text(titleFont: WhirrTypeToken.headline.font, titleLineLimit: nil, showsProgress: false)
    }
    .hidden()
    .accessibilityHidden(true)
    .overlay(alignment: .leading) {
      ViewThatFits(in: .vertical) {
        text(titleFont: WhirrTypeToken.headline.font, titleLineLimit: nil)
        text(titleFont: ItemListRowMetrics.stepDownTitleFont, titleLineLimit: nil)
      }
      .frame(minHeight: height)
    }
  }

  func text(titleFont: Font, titleLineLimit: Int?, showsProgress: Bool = true) -> some View {
    VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
      Text(title)
        .font(titleFont)
        .lineLimit(titleLineLimit)
      HStack(alignment: subtitleStatusAlignment, spacing: WhirrSpacing.xxSmall) {
        if let author {
          Text(author)
            .font(WhirrTypeToken.caption.font)
            .foregroundStyle(WashInk.secondary)
            .lineLimit(typeSize.isAccessibilitySize ? nil : metrics.authorLineLimit)
        }

        Spacer(minLength: WhirrSpacing.small)

        if showsProgress {
          if metrics.steppedTextHeight == nil {
            progress
          } else {
            // Hangs over the caption's line rather than adding height, so a status glyph never
            // decides whether a title steps down or the row grows.
            progress.frame(height: 0)
          }
        }
      }
      if let notice {
        Text(notice)
          .font(WhirrTypeToken.caption.font)
          .foregroundStyle(WashInk.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

/// Sizes to zero height when its first subview fits `steppedHeight` at the proposed width, and
/// otherwise to its second subview's height. Both subviews are measurement only.
struct SteppedTextReservation: Layout {
  let steppedHeight: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let measure = ProposedViewSize(width: proposal.width, height: nil)
    let width = proposal.width ?? subviews.map { $0.sizeThatFits(measure).width }.max() ?? 0
    guard subviews.count == 2, subviews[0].sizeThatFits(measure).height > steppedHeight else {
      return CGSize(width: width, height: 0)
    }
    return CGSize(width: width, height: subviews[1].sizeThatFits(measure).height)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    for subview in subviews {
      subview.place(
        at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
  }
}
