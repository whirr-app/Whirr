import Foundation

/// Which Podcasts root sections the reader wants to see. A device preference in `UserDefaults`
/// behind the scope's visibility key: a comma-separated list of the hidden sections, so the default
/// (everything visible) is the empty string. Pure string transforms, as `HomeSectionVisibility`.
/// Every function takes a `PodcastsRootSectionScope` (default `.connected`); a hidden token from
/// the other scope is ignored.
public enum PodcastsRootSectionVisibility {
  /// The connected app's key; `PodcastsRootSectionScope.visibilityStorageKey` names each scope's own.
  public static let storageKey = PodcastsRootSectionScope.connected.visibilityStorageKey

  public static func hidden(
    in stored: String,
    scope: PodcastsRootSectionScope = .connected
  ) -> Set<PodcastsRootSection> {
    Set(
      stored
        .split(separator: ",")
        .compactMap { PodcastsRootSection(rawValue: $0.trimmingCharacters(in: .whitespaces)) }
        .filter(scope.contains))
  }

  /// Serialised in `PodcastsRootSection.allCases` order so the stored value is stable whatever
  /// order the toggles were flipped in.
  public static func stored(hidden: Set<PodcastsRootSection>) -> String {
    PodcastsRootSection.allCases.filter(hidden.contains).map(\.rawValue).joined(separator: ",")
  }

  public static func isVisible(
    _ section: PodcastsRootSection,
    in stored: String,
    scope: PodcastsRootSectionScope = .connected
  ) -> Bool {
    hidden(in: stored, scope: scope).contains(section) == false
  }

  public static func updating(
    _ stored: String,
    section: PodcastsRootSection,
    isVisible: Bool,
    scope: PodcastsRootSectionScope = .connected
  ) -> String {
    var hidden = self.hidden(in: stored, scope: scope)
    if isVisible {
      hidden.remove(section)
    } else {
      hidden.insert(section)
    }
    return self.stored(hidden: hidden)
  }
}
