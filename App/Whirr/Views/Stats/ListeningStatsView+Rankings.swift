import AppModel
import DesignSystem
import Persistence
import SwiftUI

extension ListeningStatsView {
  private typealias Row = ListeningStatsScreenPresentation.TitleRow

  private func rankedTitles(_ summary: ListeningStatsSummary, kind: MediaKind) -> [Row] {
    ListeningStatsScreenPresentation.titleRows(
      summary.titles, catalogued: { catalogue.items[$0] }, followedShow: { followedShows[$0] }, kind: kind, limit: 5)
  }

  @ViewBuilder
  func rankings(_ summary: ListeningStatsSummary, kind: MediaKind, paired: Bool) -> some View {
    if paired {
      HStack(alignment: .top, spacing: WhirrSpacing.medium) {
        rankingColumn(summary, kind: .books)
        rankingColumn(summary, kind: .podcasts)
      }
      .listRowInsets(EdgeInsets(top: 0, leading: pageInset, bottom: WhirrSpacing.small, trailing: pageInset))
      .listRowBackground(Color.clear)
      .listRowSeparator(.hidden)
    } else {
      mostListenedPicker(kind: kind)
      let rows = rankedTitles(summary, kind: kind)
      if rows.isEmpty {
        noTitles(kind)
          .listRowInsets(
            EdgeInsets(top: WhirrSpacing.xSmall, leading: pageInset, bottom: WhirrSpacing.small, trailing: pageInset)
          )
          .listRowBackground(Color.clear)
          .listRowSeparator(.hidden)
      } else {
        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
          titleRow(row, rank: index + 1, mark: WhirrStatsPalette.tint.color)
            .editorialCardListRow(CoverWash.neutral, contentPadding: 0, horizontalInset: pageInset)
            .listRowSeparator(.hidden)
        }
      }
    }
  }

  private func rankingColumn(_ summary: ListeningStatsSummary, kind: MediaKind) -> some View {
    let rows = rankedTitles(summary, kind: kind)
    return VStack(alignment: .leading, spacing: WhirrSpacing.medium) {
      Text(ListeningStatsChartsPresentation.label(for: kind))
        .font(WhirrTypeToken.headline.font)
        .accessibilityAddTraits(.isHeader)
      if rows.isEmpty { noTitles(kind) }
      ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
        titleRow(row, rank: index + 1, mark: WhirrStatsPalette.tint.color)
          .editorialCardSurface(.neutral)
      }
    }
    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
  }

  private func noTitles(_ kind: MediaKind) -> some View {
    Text(ListeningStatsCopy.noTitles(podcasts: kind == .podcasts))
      .font(WhirrTypeToken.caption.font)
      .foregroundStyle(WhirrColorToken.textSecondary.color)
  }

  // MARK: - Titles

  @ViewBuilder
  private func titleRow(_ row: ListeningStatsScreenPresentation.TitleRow, rank: Int, mark: Color)
    -> some View
  {
    if let item = row.item {
      Button {
        onSelectItem(item)
      } label: {
        titleRowLabel(row, rank: rank, mark: mark)
      }
      .buttonStyle(.plain)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(row.accessibilityLabel)
      .accessibilityAddTraits(.isButton)
    } else {
      titleRowLabel(row, rank: rank, mark: mark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
    }
  }

  /// A show no longer followed keeps its generated cover: fetching its artwork would turn
  /// device-only listening into a request.
  @ViewBuilder
  private func titleCover(_ row: ListeningStatsScreenPresentation.TitleRow) -> some View {
    if let subject = row.washSubject {
      CoverImageView(
        itemID: subject.itemID, title: row.name, displaySize: Self.coverSize,
        client: coverClient, source: subject.artworkSource, revision: subject.artworkRevision)
    } else {
      CoverPlaceholder(title: row.name, author: row.author, state: .missing)
        .clipShape(RoundedRectangle(cornerRadius: WhirrSpacing.xxSmall))
    }
  }

  private func titleRowLabel(
    _ row: ListeningStatsScreenPresentation.TitleRow, rank: Int, mark: Color
  ) -> some View {
    HStack(alignment: .center, spacing: WhirrSpacing.small) {
      Text("\(rank)")
        .font(WhirrTypeToken.title.font)
        .foregroundStyle(WashInk.secondary)
        .monospacedDigit()
        .frame(minWidth: WhirrSpacing.large)
      titleCover(row)
        // The view takes whatever frame it is given; unframed, it fills the row.
        .frame(width: Self.coverSize, height: Self.coverSize)
      VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
        Text(row.name)
          .font(WhirrTypeToken.headline.font)
          .foregroundStyle(.primary)
          .lineLimit(2)
        if let author = row.author {
          Text(author)
            .font(WhirrTypeToken.caption.font)
            .foregroundStyle(WashInk.secondary)
            .lineLimit(1)
        }
        HStack(spacing: WhirrSpacing.xSmall) {
          ListeningStatsShareBar(share: row.share, mark: mark)
          Text(row.duration)
            .font(WhirrTypeToken.caption.font)
            .foregroundStyle(WashInk.secondary)
            .monospacedDigit()
            .fixedSize()
        }
      }
    }
    .padding(EditorialCardListRowModifier.contentPadding)
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
  }

}
