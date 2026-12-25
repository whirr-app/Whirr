import AppModel
import Foundation
import Observation

/// The Podcasts root's device preferences (which sections show, and in what order), republished
/// once per change rather than once per `UserDefaults` write. Separate from
/// `HomeSectionPreferencesStore` so a Home reorder never invalidates this tab root, and the other
/// way round. See that type for why this is not `@AppStorage`.
///
/// One store per `PodcastsRootSectionScope`: the connected tab and the podcasts-only Home read
/// their own pair of keys, and neither store reacts to the other's.
@MainActor
@Observable
final class PodcastsSectionPreferencesStore {
  static let shared = PodcastsSectionPreferencesStore(scope: .connected)
  static let sharedPodcastsOnly = PodcastsSectionPreferencesStore(scope: .podcastsOnly)

  static func shared(for scope: PodcastsRootSectionScope) -> PodcastsSectionPreferencesStore {
    switch scope {
    case .connected: shared
    case .podcastsOnly: sharedPodcastsOnly
    }
  }

  let scope: PodcastsRootSectionScope
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private var observer: NSObjectProtocol?

  /// The comma-separated list of hidden sections, nil when never stored. Empty and nil differ:
  /// see `PodcastsRootSectionPreferences`, which is the only thing that should interpret these.
  private(set) var hiddenSections: String?
  private(set) var sectionOrder: String?

  /// The effective order and hidden set, by the one rule Home and Settings share.
  var preferences: PodcastsRootSectionPreferences {
    PodcastsRootSectionPreferences.resolve(
      storedOrder: sectionOrder, storedHidden: hiddenSections, scope: scope)
  }

  init(scope: PodcastsRootSectionScope = .connected, defaults: UserDefaults = .standard) {
    self.scope = scope
    self.defaults = defaults
    self.hiddenSections = Self.string(scope.visibilityStorageKey, in: defaults)
    self.sectionOrder = Self.string(scope.orderStorageKey, in: defaults)
    observer = NotificationCenter.default.addObserver(
      forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.reread()
      }
    }
  }

  deinit {
    if let observer { NotificationCenter.default.removeObserver(observer) }
  }

  /// Persists an edit: both keys, always, so an edit to one never lets the other fall back to a
  /// default (a first drag revealing a default-hidden section). Called only from an edit, never on
  /// appear or read, so an untouched install keeps taking the scope's defaults.
  func save(_ preferences: PodcastsRootSectionPreferences) {
    defaults.set(preferences.storedOrder, forKey: scope.orderStorageKey)
    defaults.set(preferences.storedHidden, forKey: scope.visibilityStorageKey)
    reread()
  }

  private func reread() {
    let hidden = Self.string(scope.visibilityStorageKey, in: defaults)
    if hidden != hiddenSections { hiddenSections = hidden }
    let order = Self.string(scope.orderStorageKey, in: defaults)
    if order != sectionOrder { sectionOrder = order }
  }

  private static func string(_ key: String, in defaults: UserDefaults) -> String? {
    defaults.string(forKey: key)
  }
}
