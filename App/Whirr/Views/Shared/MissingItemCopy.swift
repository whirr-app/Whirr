import Persistence

/// The words for an item the server still lists but whose files its last scan did not find, shared
/// by Library rows and tiles, collections, playlists and the book page.
nonisolated enum MissingItemCopy {
  static let label = "Missing from server"

  static func notice(for item: ItemSummary) -> String? { item.isMissing ? label : nil }
}
