import AppModel
import Foundation
import Persistence
import SwiftUI
import Testing

@testable import Whirr

/// The row layout of the author and series destinations: an author lists each series as one row
/// that opens it, then its loose books; a series lists its books in reading order.
@Suite struct AuthorSeriesRowsPresentationTests {
  @Test func directoryReflows() {
    typealias Rows = AuthorSeriesRowsPresentation
    #expect(Rows.authorColumns(width: 799, typeSize: .large) == 1)
    #expect(Rows.authorColumns(width: 800, typeSize: .large) == 2)
    #expect(Rows.authorColumns(width: 1600, typeSize: .accessibility1) == 1)
  }

  // MARK: - Which layout

  @Test("an author's series become rows of their own, and its loose books follow as book rows")
  func authorSplitsSeriesFromBooks() {
    let sections = AuthorSeriesSection.sections(from: [
      Self.row(title: "Children of Time", series: "Children of Time #1"),
      Self.row(title: "Children of Ruin", series: "Children of Time #2"),
      Self.row(title: "Bear Head", series: "Dogs of War #2"),
      Self.row(title: "Cage of Souls"),
    ])

    let layout = AuthorSeriesRowsPresentation.layout(
      for: sections, target: .author(id: "author-1"))

    guard case .author(let series, let books) = layout else {
      Issue.record("expected the author layout, got \(layout)")
      return
    }
    #expect(series.map(\.displayName) == ["Children of Time", "Dogs of War"])
    #expect(books.map(\.row.title) == ["Cage of Souls"])
  }

  /// An editions card groups an audiobook and an ebook of one standalone title. On a phone each is
  /// its own row: they are separate server items with separate actions.
  @Test("a standalone title held in both formats draws one book row per edition")
  func editionsBecomeOneRowEach() {
    let sections = AuthorSeriesSection.sections(from: [
      Self.row(id: "a", title: "Elder Race", category: .audiobook),
      Self.row(id: "e", title: "Elder Race", category: .ebook),
    ])

    let layout = AuthorSeriesRowsPresentation.layout(
      for: sections, target: .authorName(name: "Adrian Tchaikovsky"))

    guard case .author(let series, let books) = layout else {
      Issue.record("expected the author layout, got \(layout)")
      return
    }
    #expect(series.isEmpty)
    #expect(books.map(\.row.entityID) == ["a", "e"])
    #expect(Set(books.map(\.id)).count == 2)
  }

  @Test("a series destination lists every book in reading order")
  func seriesListsBooksInOrder() {
    let rows = [
      Self.row(title: "Dragonfly Falling", series: "Shadows of the Apt #2"),
      Self.row(title: "Empire in Black and Gold", series: "Shadows of the Apt #1"),
    ]
    let sections = AuthorSeriesSection.sections(from: rows)

    let layout = AuthorSeriesRowsPresentation.layout(
      for: sections, target: .series(id: "series-1"))

    guard case .series(let books) = layout else {
      Issue.record("expected the series layout, got \(layout)")
      return
    }
    #expect(books.map(\.row.title) == ["Empire in Black and Gold", "Dragonfly Falling"])
  }

  /// Both headings or neither: a page holding only series, or only loose books, has nothing to
  /// tell apart.
  @Test("the Series and Books headings appear only when the page holds both")
  func headingsOnlySeparate() {
    let both = AuthorSeriesSection.sections(from: [
      Self.row(title: "Children of Time", series: "Children of Time #1"),
      Self.row(title: "Cage of Souls"),
    ])
    let seriesOnly = AuthorSeriesSection.sections(from: [
      Self.row(title: "Children of Time", series: "Children of Time #1")
    ])

    #expect(
      AuthorSeriesRowsPresentation.layout(for: both, target: .author(id: "a")).showsHeadings)
    #expect(
      AuthorSeriesRowsPresentation.layout(for: seriesOnly, target: .author(id: "a")).showsHeadings
        == false)
  }

  /// A narrator's series row would open the whole series, not the narrator's share of it, so the
  /// narrator page keeps its cards.
  @Test("author and series pages use rows at both widths")
  func rowsAreForAuthorAndSeriesPages() {
    #expect(AuthorSeriesRowsPresentation.drawsRows(target: .author(id: "a")))
    #expect(AuthorSeriesRowsPresentation.drawsRows(target: .seriesName(name: "s")))
    #expect(!AuthorSeriesRowsPresentation.drawsRows(target: .narrator(name: "n")))
  }

  // MARK: - Book rows

  @Test("the reading-order gutter drops the hash and keeps a fractional sequence")
  func sequenceGutter() {
    #expect(
      AuthorSeriesRowsPresentation.sequenceGutter(
        for: Self.row(title: "One", series: "Apt #1")) == "1")
    #expect(
      AuthorSeriesRowsPresentation.sequenceGutter(
        for: Self.row(title: "Novella", series: "Discworld #2.5")) == "2.5")
    #expect(
      AuthorSeriesRowsPresentation.sequenceGutter(for: Self.row(title: "Loose", series: "Apt"))
        == nil)
  }

  @Test("a series with no numbered book draws no gutter")
  func unsequencedSeriesHasNoGutter() {
    let numbered = AuthorSeriesSection.sections(from: [
      Self.row(title: "One", series: "Apt #1"), Self.row(title: "Loose", series: "Apt"),
    ])
    let unnumbered = AuthorSeriesSection.sections(from: [
      Self.row(title: "One", series: "Apt"), Self.row(title: "Two", series: "Apt"),
    ])

    func books(_ sections: [AuthorSeriesSection]) -> [AuthorSeriesBookEntry] {
      guard
        case .series(let books) = AuthorSeriesRowsPresentation.layout(
          for: sections, target: .series(id: "s"))
      else { return [] }
      return books
    }
    #expect(AuthorSeriesRowsPresentation.showsSequenceGutter(for: books(numbered)))
    #expect(AuthorSeriesRowsPresentation.showsSequenceGutter(for: books(unnumbered)) == false)
  }

  /// The gutter already says where a book sits, so a series row's line under the title does not
  /// repeat it. An author's loose books have no gutter and keep the line as the tile drew it.
  @Test("a book row's detail line drops the sequence only when the gutter shows it")
  func bookDetailDefersToTheGutter() {
    let row = Self.row(title: "Children of Time", series: "Children of Time #1", duration: 3_600)

    #expect(AuthorSeriesRowsPresentation.bookDetail(for: row, showsSequenceGutter: true) == "1h")
    #expect(
      AuthorSeriesRowsPresentation.bookDetail(for: row, showsSequenceGutter: false) == "#1 · 1h")
  }

  // MARK: - Series rows

  @Test("a series row counts its books once paging has finished, and names the series to open")
  func seriesRowCopy() throws {
    let section = try #require(
      AuthorSeriesSection.sections(from: [
        Self.row(title: "Children of Time", series: "Children of Time #1"),
        Self.row(title: "Children of Ruin", series: "Children of Time #2"),
      ]).first)

    #expect(AuthorSeriesRowsPresentation.seriesDetail(for: section, hasMore: false) == "2 books")
    #expect(AuthorSeriesRowsPresentation.seriesDetail(for: section, hasMore: true) == nil)
    #expect(
      AuthorSeriesRowsPresentation.seriesAccessibilityLabel(for: section, hasMore: false)
        == "Children of Time, series, 2 books")
    #expect(
      AuthorSeriesRowsPresentation.seriesRoute(for: section)
        == .seriesName(name: "Children of Time"))
    // Route equality ignores the seed, so read it out.
    guard case .seriesName(_, let authorSeed) = AuthorSeriesRowsPresentation.seriesRoute(for: section)
    else {
      Issue.record("Expected a series route")
      return
    }
    #expect(authorSeed == "Adrian Tchaikovsky")
  }

  @Test("a series row lists the kinds its books come in, audiobooks first")
  func seriesRowKinds() throws {
    let section = try #require(
      AuthorSeriesSection.sections(from: [
        Self.row(id: "e", title: "B", series: "S #2", category: .ebook),
        Self.row(id: "a", title: "A", series: "S #1", category: .audiobook),
        Self.row(id: "e2", title: "C", series: "S #3", category: .ebook),
      ]).first)

    #expect(AuthorSeriesRowsPresentation.categories(in: section) == [.audiobook, .ebook])
  }

  private static func row(
    id: String? = nil,
    title: String,
    series: String? = nil,
    category: ItemMediaCategory = .audiobook,
    duration: Double? = nil
  ) -> SearchResultRow {
    SearchResultRow(
      kind: .book, entityID: id ?? "item-\(title)", title: title, subtitle: "Adrian Tchaikovsky",
      mediaCategory: category, seriesName: series, durationSeconds: duration, libraryID: "lib")
  }
}
