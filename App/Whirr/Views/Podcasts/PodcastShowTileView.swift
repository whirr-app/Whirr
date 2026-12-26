import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI

/// The square-cover tile both the Podcasts root's bounded preview (`PodcastsView`) and the
/// all-shows page (`PodcastShowsView`) render for one podcast show, so the cover/title/publisher
/// layout lives in one place. Long-press context menus stay attached at each call site, since
/// they differ slightly by surface (`ItemContextMenu`'s `surface:` argument).
struct PodcastShowTileView: View {
  let show: ItemSummary
  let coverClient: any ArtworkServing
  let cardSize: CGFloat
  let wash: CoverWash?
  let attentionRow: PodcastsViewPresentation.ShowTileAttentionRow
  /// Where this show came from, drawn as a mark in the artwork's trailing corner rather than a
  /// caption line under the publisher. `nil` (the common case) for a tile that is not the marked
  /// exception, or that sits in a grid whose own title already answers the question.
  /// `PodcastsViewPresentation.showTileSourceMark` decides which.
  let sourceMark: PodcastsViewPresentation.ShowTileSourceMark?
  let onSelect: () -> Void
  /// The Library's Compact layout: a two-line title and no publisher line, which VoiceOver still
  /// reads. Decided by `PodcastShowGridDensity.drawsCompactTiles`, never at accessibility sizes.
  let isCompact: Bool
  /// Recent unplayed releases, drawn in the cover's leading corner. `nil` wherever the surface
  /// shows no badge (Downloads, edit mode, badges off) or the count is unavailable.
  let episodeBadgeCount: Int?

  init(
    show: ItemSummary,
    coverClient: any ArtworkServing,
    cardSize: CGFloat,
    wash: CoverWash? = nil,
    attentionRow: PodcastsViewPresentation.ShowTileAttentionRow = .omitted,
    sourceMark: PodcastsViewPresentation.ShowTileSourceMark? = nil,
    isCompact: Bool = false,
    episodeBadgeCount: Int? = nil,
    onSelect: @escaping () -> Void
  ) {
    self.show = show
    self.coverClient = coverClient
    self.cardSize = cardSize
    self.wash = wash
    self.attentionRow = attentionRow
    self.sourceMark = sourceMark
    self.onSelect = onSelect
    self.isCompact = isCompact
    self.episodeBadgeCount = episodeBadgeCount
  }

  var body: some View {
    Button(action: onSelect) {
      VStack(alignment: .leading, spacing: isCompact ? WhirrSpacing.xxSmall : WhirrSpacing.xSmall) {
        cover
          .aspectRatio(PodcastsViewPresentation.coverAspectRatio, contentMode: .fit)
          .frame(maxWidth: .infinity)

        // Each text area reserves its maximum line count, so a one-line title or missing
        // publisher doesn't leave a shorter tile than its neighbours. One reserving `Text` per
        // line, not a hidden sample behind it: tiles are built while scrolling, and the sample
        // doubled the text each one creates. The recovery line is reserved the same way, but
        // only when the grid shows it (`ShowTileAttentionRow`).
        Text(show.title)
          .font(isCompact ? WhirrTypeToken.subheadline.font.weight(.semibold) : WhirrTypeToken.headline.font)
          .foregroundStyle(.primary)
          .lineLimit(PodcastsViewPresentation.showTileTitleReservedLineCount, reservesSpace: true)

        // A space, not an empty string: an empty `Text` reserves no line. Compact draws no
        // publisher line; the label below still speaks it.
        let author = PodcastsViewPresentation.showTileAuthor(show.author)
        if isCompact == false {
          Text(author ?? " ")
            .font(WhirrTypeToken.caption.font)
            .foregroundStyle(WashInk.secondary)
            .lineLimit(1, reservesSpace: true)
            .accessibilityHidden(author == nil)
        }

        if attentionRow != .omitted {
          Text(PodcastShowRecoveryPresentation.title)
            .font(WhirrTypeToken.caption.font)
            .foregroundStyle(WashInk.secondary)
            .lineLimit(1, reservesSpace: true)
            .opacity(attentionRow == .shown ? 1 : 0)
            .accessibilityHidden(attentionRow != .shown)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .editorialCardSurface(wash, fadesInLightMode: true)
      // The cover's glow draws past the artwork; the card's own shape is where it stops.
      .clipShape(
        RoundedRectangle(
          cornerRadius: wash == nil ? 0 : EditorialCardSurfaceModifier.cornerRadius,
          style: .continuous))
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .modifier(CompactTileLabel(isCompact: isCompact, show: show, attentionRow: attentionRow))
    // The corner marks are decorative, so the source and count they stand for are spoken here.
    .accessibilityValue(
      PodcastShowsViewPresentation.tileAccessibilityValue(
        sourceLabel: sourceMark?.accessibilityLabel, episodeBadgeCount: episodeBadgeCount)
    )
    .accessibilityHint(PodcastShowsViewPresentation.tileAccessibilityHint)
  }

  /// The tile's cover. It glows on a drained wash, as Home's covers do: podcast artwork is
  /// usually a flat square, and without the glow the dark tile has no colour beyond the cover.
  var cover: CoverImageView {
    CoverImageView(
      itemID: show.serverItemId, title: show.title,
      displaySize: cardSize, client: coverClient, source: show.providerArtworkSource,
      role: .homeCard,
      artworkMarks: CoverArtworkMarks(sourceSymbol: sourceMark?.symbolName, count: episodeBadgeCount),
      artworkGlow: true,
      revision: show.artworkRevision
    )
  }
}

/// Compact hides the publisher line, so the combined label would lose it. The full label is
/// spelled out instead: title, publisher, then the feed warning when it is shown.
private struct CompactTileLabel: ViewModifier {
  let isCompact: Bool
  let show: ItemSummary
  let attentionRow: PodcastsViewPresentation.ShowTileAttentionRow

  func body(content: Content) -> some View {
    if isCompact {
      content.accessibilityLabel(
        PodcastShowsViewPresentation.compactTileAccessibilityLabel(
          title: show.title,
          author: PodcastsViewPresentation.showTileAuthor(show.author),
          warning: attentionRow == .shown ? PodcastShowRecoveryPresentation.title : nil))
    } else {
      content
    }
  }
}
