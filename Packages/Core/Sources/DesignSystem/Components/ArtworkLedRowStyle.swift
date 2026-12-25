import SwiftUI

/// How an artwork-led row (`PodcastEpisodeCardRow`, `MediaItemSummaryRow`) is drawn.
///
/// `card` is the artwork-washed card with a creator line above the title. `plain` is a list row
/// on the page: no fill, the title first and the creator at the start of the line beneath it, and
/// a hairline between rows. A long list of cards reads as stripes of near-identical washes, so a
/// plain row leaves the colour to the artwork.
public enum ArtworkLedRowStyle: Sendable, CaseIterable {
  case card
  case plain
}

extension ArtworkLedRowMetrics {
  /// Where a plain row's hairline starts: under the copy column, past the artwork. Every
  /// artwork-led row draws its cover at the one thumbnail size, so one inset serves both rows.
  public static var plainSeparatorLeadingInset: CGFloat {
    WhirrMetric.thumbnailCoverSize + WhirrSpacing.small
  }

  /// A plain row's padding above and below its copy, inside its tap shape.
  public static var plainVerticalPadding: CGFloat { WhirrSpacing.small }
}

extension View {
  /// The hairline under a plain row, from the copy column to the trailing edge.
  ///
  /// The row draws it, not `List`: the same rows are listed both inside a `List` and outside one
  /// (the Podcasts page's Latest Episodes), and a disclosed folder's label is a row whose system
  /// separator its children would share. Drawn as an overlay so it adds no height. A row with no
  /// artwork of its own, set in to a neighbour's copy column, passes a `leadingInset` of 0.
  public func plainRowSeparator(
    isShown: Bool, leadingInset: CGFloat = ArtworkLedRowMetrics.plainSeparatorLeadingInset
  ) -> some View {
    overlay(alignment: .bottom) {
      if isShown {
        Divider()
          .padding(.leading, leadingInset)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
    }
  }

  /// The `List` traits for a plain artwork-led row: no cell fill, no system separator (the row
  /// draws its own), and the page column's horizontal inset with no vertical one, so rows touch
  /// and their hairlines are the gap.
  public func plainArtworkListRow(horizontalInset: CGFloat = WhirrSpacing.medium) -> some View {
    listRowInsets(EdgeInsets(top: 0, leading: horizontalInset, bottom: 0, trailing: horizontalInset))
      .listRowSeparator(.hidden)
      .listRowBackground(Color.clear)
  }
}
