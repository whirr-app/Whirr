import AppModel

/// The shell indicator's copy. Which entries hold it up is `DownloadActivitySummary`'s rule.
enum DownloadActivityPresentation {
  static let systemImage = "arrow.down"
  static let accessibilityHint = "Opens Downloads."

  static func accessibilityLabel(_ summary: DownloadActivitySummary) -> String {
    let books = counted(summary.bookCount, "book", "books")
    let episodes = counted(summary.episodeCount, "episode", "episodes")
    let what = [books, episodes].compactMap(\.self).joined(separator: " and ")
    return "Downloading \(what), \(summary.percent)%"
  }

  private static func counted(_ count: Int, _ one: String, _ many: String) -> String? {
    switch count {
    case 0: nil
    case 1: "1 \(one)"
    default: "\(count) \(many)"
    }
  }
}
