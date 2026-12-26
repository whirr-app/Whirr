import AppModel
import DesignSystem
import Foundation
import Persistence
import SwiftUI

/// One book on the row layout, with the section it came from: the spoken label names the series
/// a row belongs to even where the row does not draw it.
struct AuthorSeriesBookEntry: Identifiable, Equatable {
  let row: SearchResultRow
  let section: AuthorSeriesSection

  /// Section and item together: an editions section holds one title's audiobook and ebook, each a
  /// distinct server item, and the same item never appears in two sections.
  var id: String { "\(section.id)/\(row.entityID)" }
}

/// The row layout of the author and series destinations, derived from the model's sections
/// without changing them: narrators still draw their sections as cards.
enum AuthorSeriesRowsLayout: Equatable {
  /// An author's series, one row each that opens the series's own page, then the books that belong
  /// to no series.
  case author(series: [AuthorSeriesSection], books: [AuthorSeriesBookEntry])
  /// A series's books in reading order, each led by its number.
  case series(books: [AuthorSeriesBookEntry])

  /// "Series" and "Books" headings exist to tell the two runs apart, so a page holding only one
  /// of them draws neither.
  var showsHeadings: Bool {
    guard case .author(let series, let books) = self else { return false }
    return series.isEmpty == false && books.isEmpty == false
  }
}

enum AuthorSeriesRowsPresentation {
  static let seriesHeading = "Series"

  static func authorColumns(width: CGFloat, typeSize: DynamicTypeSize) -> Int {
    width.isFinite && width >= 800 && typeSize <= .xLarge ? 2 : 1
  }

  /// A narrator page keeps its cards: a series row there would open
  /// the whole series, not the narrator's share of it, and the series page has no narrator filter.
  static func drawsRows(target: AuthorSeriesModel.Target) -> Bool {
    !target.isNarratorDestination
  }

  static func layout(
    for sections: [AuthorSeriesSection], target: AuthorSeriesModel.Target
  ) -> AuthorSeriesRowsLayout {
    guard target.isSeriesDestination == false else {
      return .series(books: entries(in: sections))
    }
    var series: [AuthorSeriesSection] = []
    var books: [AuthorSeriesBookEntry] = []
    for section in sections {
      if case .series = section.kind {
        series.append(section)
      } else {
        books += entries(in: [section])
      }
    }
    return .author(series: series, books: books)
  }

  private static func entries(in sections: [AuthorSeriesSection]) -> [AuthorSeriesBookEntry] {
    sections.flatMap { section in
      section.rows.map { AuthorSeriesBookEntry(row: $0, section: section) }
    }
  }

  // MARK: - Book rows

  /// Library's title rows' rung and size, so a book's cover is decoded once for both screens and
  /// the detail's palette is prepared from the variant the row drew.
  static let artworkRole: CoverImageView.Role = .libraryThumbnail
  static let artworkDisplaySize: CGFloat = WhirrMetric.thumbnailCoverSize

  /// The reading-order number without its `#`, which a column of numbers does not need.
  static func sequenceGutter(for row: SearchResultRow) -> String? {
    guard let sequence = AuthorSeriesRowPresentation.sequenceDetail(for: row) else { return nil }
    return String(sequence.drop { $0 == "#" })
  }

  /// A series whose books carry no numbers, or the unsequenced fallback, would reserve an empty
  /// column on every row.
  static func showsSequenceGutter(for books: [AuthorSeriesBookEntry]) -> Bool {
    books.contains { sequenceGutter(for: $0.row) != nil }
  }

  /// Long enough to read as a proportion, short enough to leave the caption its line.
  static let progressBarWidth: CGFloat = 96

  /// The line under a book's title. The gutter already says where the book sits in its series.
  static func bookDetail(for row: SearchResultRow, showsSequenceGutter: Bool) -> String? {
    guard showsSequenceGutter else { return AuthorSeriesRowPresentation.tileDetail(for: row) }
    return AuthorSeriesRowPresentation.durationDetail(for: row)
  }

  // MARK: - Series rows

  static func seriesDetail(for section: AuthorSeriesSection, hasMore: Bool) -> String? {
    AuthorSeriesCopy.itemCountText(for: section, hasMore: hasMore)
  }

  static func seriesAccessibilityLabel(for section: AuthorSeriesSection, hasMore: Bool) -> String {
    [section.displayName, "series", seriesDetail(for: section, hasMore: hasMore)]
      .compactMap { $0 }
      .joined(separator: ", ")
  }

  /// By name, the way an item's series link opens it: the section carries the series's name as
  /// its books state it, not the server's series id.
  static func seriesRoute(for section: AuthorSeriesSection) -> NavigationModel.Route {
    ItemMetadataNavigationPresentation.route(
      for: .series(name: section.displayName, author: AuthorSeriesCopy.seriesSummary(for: section)))
  }

  /// The kinds a series's books come in, in `ItemMediaCategory` order so a row's glyphs never
  /// reorder as pages arrive.
  static func categories(in section: AuthorSeriesSection) -> [ItemMediaCategory] {
    let present = Set(section.rows.compactMap(\.mediaCategory))
    return ItemMediaCategory.allCases.filter(present.contains)
  }

  /// Up to three covers fan behind a series row, in reading order.
  static func coverItems(in section: AuthorSeriesSection) -> [ItemSummary] {
    section.rows.prefix(3).map { AuthorSeriesRowPresentation.itemSummary(for: $0) }
  }
}
