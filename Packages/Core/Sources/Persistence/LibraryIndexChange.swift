/// What a Spotlight upkeep pass must re-read. Persistence names the scope; AppModel owns the
/// domains each scope is authoritative for.
public enum LibraryIndexChange: Hashable, Sendable {
  case full
  case catalogue(String)
  case nativeCatalogue, personal, suggestions
  /// Both affect personal membership, but only content changes can invalidate donations.
  case serverEpisodes, nativeEpisodes
}

extension Set where Element == LibraryIndexChange {
  public var includesPersonal: Bool {
    !isDisjoint(with: [.full, .personal, .serverEpisodes, .nativeEpisodes])
  }
}
