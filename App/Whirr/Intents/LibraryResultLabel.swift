import Persistence

/// The second line of a system search result, which tells a book from the series or author of the
/// same name. Built only from fields the index already carries (SECURITY.md 10a): never a
/// description, show note, library name or listening progress.
@available(iOS 27.0, *)
nonisolated enum LibraryResultLabel {
  static func text(for row: SpotlightLibraryEntry) -> String {
    switch row.kind {
    case .book, .ebook: text(row.kind, detail: row.author)
    case .show: text(.show, detail: row.author)
    case .episode: text(.episode, detail: row.showTitle)
    case .author, .series: text(row.kind, bookCount: row.bookCount)
    }
  }

  static func text(_ kind: SpotlightLibraryEntry.Kind, detail: String? = nil, bookCount: Int? = nil) -> String {
    let name =
      switch kind {
      case .book: "Audiobook"
      case .ebook: "eBook"
      case .show: "Podcast"
      case .episode: "Episode"
      case .author: "Author"
      case .series: "Series"
      }
    let count = bookCount.flatMap { $0 > 0 ? ($0 == 1 ? "1 book" : "\($0) books") : nil }
    return [name, detail, count].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
  }
}
