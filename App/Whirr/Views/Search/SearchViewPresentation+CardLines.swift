import AppModel
import Foundation
import Persistence
import SwiftUI

/// What one search card draws. The card reserves the same box whatever these hold, so every card at
/// one text size is one height.
struct SearchCardLines: Equatable {
  let title: String
  /// The series with its sequence, on its own meta line when the title leaves room.
  let series: String?
  /// The contributor line's forms, fullest first. The card draws the first that fits whole, so
  /// text is dropped by choice rather than cut off mid-name.
  let contributorCandidates: [String]

  /// The meta lines the card tries under the title, in order: the series on its own line above each
  /// contributor form, then the series folded onto each contributor form, which frees a line for a
  /// longer title.
  var metaArrangements: [[String]] {
    guard let series else { return contributorCandidates.map { [$0] } }
    return contributorCandidates.map { [series, $0] }
      + contributorCandidates.map { ["\(series)\(Self.metaSeparator)\($0)"] }
  }

  static let metaSeparator = " · "
}

extension SearchViewPresentation {
  /// Two title lines sit above separate series and contributor lines, and hold all but 12 titles in
  /// a 1,121-item library at the card's text width. A longer title takes a third line by folding
  /// the series onto the contributor line. Three hold every title in that library but one omnibus,
  /// which is cut off at three.
  static let cardLongTitleLineCount = 3

  /// Larger than Library's thumbnail, since the reserved lines make the card taller than 56
  /// points; at 84 the text column narrows enough that long series names need a second line.
  static let cardCoverSize: CGFloat = 72

  static func cardLines(for row: SearchResultRow, showTitles: [String: String]) -> SearchCardLines {
    switch row.kind {
    case .book, .podcast:
      return SearchCardLines(
        title: row.title, series: trimmedSeriesName(row),
        contributorCandidates: itemContributorCandidates(for: row))
    case .episode:
      // An episode's leading number moves to its show line: a search card has no date line.
      let show = PodcastCopy.numbered(
        episodeShowName(for: row, showTitles: showTitles),
        episodeNumber: NumberedEpisodeTitle(row.title).number)
      return SearchCardLines(
        title: displayTitle(for: row), series: nil, contributorCandidates: [show])
    case .author, .series:
      return SearchCardLines(
        title: row.title, series: nil, contributorCandidates: [entityContributorLine(for: row)])
    }
  }

  /// `"First and N others"` for a comma-separated contributor list, led by `leading` when it names
  /// one of them. `nil` for a single contributor, which has nothing to condense.
  static func condensedContributors(_ list: String, leading: String? = nil) -> String? {
    var names = list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { $0.isEmpty == false }
    guard names.count > 1 else { return nil }
    if let leading,
      let index = names.firstIndex(where: { $0.caseInsensitiveCompare(leading) == .orderedSame })
    {
      names.insert(names.remove(at: index), at: 0)
    }
    let others = names.count - 1
    return "\(names[0]) and \(others) \(others == 1 ? "other" : "others")"
  }

  /// A match on a field the card does not already show (narrator, tag, genre) leads, so the row
  /// says why it matched; the author follows as the fallback when that reason does not fit.
  /// Title, author and series matches add nothing: the card already shows those fields.
  private static func itemContributorCandidates(for row: SearchResultRow) -> [String] {
    var candidates: [String] = []
    if let reason = row.matchReason, shownFields.contains(reason.field) == false,
      let reasonText = SearchCopy.matchReasonText(reason, rowTitle: row.title)
    {
      candidates.append(reasonText)
      if let text = reason.text, let condensed = condensedContributors(text),
        let condensedText = SearchCopy.matchReasonText(
          SearchMatchReason(field: reason.field, text: condensed), rowTitle: row.title)
      {
        candidates.append(condensedText)
      }
    }
    let author = row.subtitle?.trimmingCharacters(in: .whitespaces)
    guard let author, author.isEmpty == false else { return candidates + [unknownAuthor] }
    candidates.append(author)
    let matchedAuthor = authorFields.contains(row.matchReason?.field ?? "") ? row.matchReason?.text : nil
    if let condensed = condensedContributors(author, leading: matchedAuthor) {
      candidates.append(condensed)
    }
    return candidates
  }

  /// Field names, in both producers' spellings (`SearchCopy.matchReasonFieldLabels`), whose value
  /// the card already draws.
  private static let authorFields: Set<String> = ["author", "authors"]
  private static let shownFields: Set<String> = authorFields.union([
    "title", "series", "seriesName",
  ])

  /// A row's series, or `nil` when absent or blank.
  private static func trimmedSeriesName(_ row: SearchResultRow) -> String? {
    guard let series = row.seriesName?.trimmingCharacters(in: .whitespacesAndNewlines),
      series.isEmpty == false
    else { return nil }
    return series
  }

  /// An author or series row has no contributor of its own: the match reason when present, else
  /// the entity's kind.
  private static func entityContributorLine(for row: SearchResultRow) -> String {
    if let reasonText = SearchCopy.matchReasonText(row.matchReason, rowTitle: row.title) {
      return reasonText
    }
    return row.kind == .series ? "Series" : "Author"
  }
}
