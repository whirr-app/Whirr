import Foundation
import Persistence

extension SearchModel {
  /// Address shapes that hold a link worth guarding: any `scheme://`, a `www.` host, or a host
  /// with a query string (where feed tokens usually live). Narrower than `PodcastSearchInput`,
  /// whose directory field treats anything address-like as a mistaken paste: here a book title
  /// such as "Node.js/Express" or "Notes//Drafts" is a real query.
  private nonisolated static let linkShapes = [
    #"\b[a-z][a-z0-9+.-]*://\S"#,
    #"(?<![\w.])www\.[\w-]+\.\S"#,
    #"(?<![\w.])[\w-]+(?:\.[\w-]+)+(?:/\S*)?\?\S*="#,
  ]

  /// A pasted feed address can carry a private token, so link-shaped text never reaches the
  /// server fan-out, the local read or recents.
  public nonisolated static func isLinkShaped(_ text: String) -> Bool {
    linkShapes.contains { text.range(of: "(?i)" + $0, options: .regularExpression) != nil }
  }

  /// Hides link-shaped recents and removes them from the store. Recents recorded before the guard
  /// existed may hold a feed address; each launch's first emission clears them, and the store's
  /// own observation then delivers the cleaned list.
  func purgingLinkShapedRecents(_ value: [RecentSearchQuery]) -> [RecentSearchQuery] {
    let linkShaped = value.filter { Self.isLinkShaped($0.displayQuery) }
    guard linkShaped.isEmpty == false else { return value }
    let store = recentSearchStore
    Task {
      for recent in linkShaped { try? await store.clear(query: recent.displayQuery) }
    }
    return value.filter { Self.isLinkShaped($0.displayQuery) == false }
  }
}
