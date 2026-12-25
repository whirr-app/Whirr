import DesignSystem
import Foundation
import Observation

/// How a shows grid displays its shows: the podcasts-only Library offers the choice, and so do
/// the connected Podcasts root and its Your Shows page, which share one. A device preference: the
/// keys are deliberately absent from `ICloudSettingsSync.syncedKeys`, so a phone and a tablet can
/// differ. Every other grid draws `.standard`.
nonisolated enum PodcastShowGridDensity: String, CaseIterable, Sendable {
  case standard
  case compact
  case list

  /// Which mode's choice a value is. Each keeps its own key: connected List rows state totals only
  /// for followed shows, and connected mode offers no Hide Caught Up, so the two diverge.
  enum Scope: Sendable, Equatable {
    case podcastsOnly
    case connected

    var storageKey: String {
      switch self {
      case .podcastsOnly: "podcastsOnly.library.showGridDensity"
      case .connected: "podcasts.showGridDensity"
      }
    }

    /// Hide Caught Up needs full counts, which server shows lack.
    var offersHideCaughtUp: Bool { self == .podcastsOnly }
  }

  static let hideCaughtUpKey = "podcastsOnly.library.hideCaughtUp"

  var label: String {
    switch self {
    case .standard: "Standard"
    case .compact: "Compact"
    case .list: "List"
    }
  }

  var systemImage: String {
    switch self {
    case .standard: "square.grid.2x2"
    case .compact: "square.grid.3x3"
    case .list: "list.bullet"
    }
  }

  /// Compact's adaptive minimum. Three columns need
  /// `tile <= (width - 2 * inset + spacing) / 3 - spacing`: with the 16 pt compact inset and 12 pt
  /// spacing that is 106 pt at 375, 111 at 390 and 115 at 402. 104 leaves room on all three, and
  /// still includes the 24 pt card chrome a washed tile draws inside its width.
  static let compactTileWidth: CGFloat = 104

  /// The artwork Compact requests: its cover is about 80 pt, so the standard 140 pt request would
  /// decode far more than a 200-show grid draws.
  static let compactCardSize: CGFloat = 96

  /// The grid's adaptive minimum. Accessibility text sizes always take the larger accessibility
  /// width, whatever was chosen, and the choice returns when the text size does.
  func tileWidth(isAccessibilitySize: Bool) -> CGFloat {
    guard isAccessibilitySize == false, self == .compact else {
      return PodcastsViewPresentation.showGridTileWidth(isAccessibilitySize: isAccessibilitySize)
    }
    return Self.compactTileWidth
  }

  /// Whether tiles draw compactly: never at accessibility sizes, where the grid is standard.
  func drawsCompactTiles(isAccessibilitySize: Bool) -> Bool {
    self == .compact && isAccessibilitySize == false
  }

  /// A missing or unknown stored value is `.standard`.
  static func stored(_ rawValue: String?) -> PodcastShowGridDensity {
    rawValue.flatMap(PodcastShowGridDensity.init(rawValue:)) ?? .standard
  }
}

/// One screen's layout choice, device-local and republished once per change. Not `@AppStorage`:
/// the shell is a tab root, and that invalidates on any `UserDefaults` write (see
/// `HomeSectionPreferencesStore`).
@MainActor
@Observable
final class PodcastShowGridDensityStore {
  static let shared = PodcastShowGridDensityStore()
  static let connected = PodcastShowGridDensityStore(scope: .connected)

  @ObservationIgnored private let defaults: UserDefaults
  let scope: PodcastShowGridDensity.Scope
  private(set) var density: PodcastShowGridDensity

  /// Always false where the scope does not offer it.
  private(set) var hideCaughtUp: Bool

  init(scope: PodcastShowGridDensity.Scope = .podcastsOnly, defaults: UserDefaults = .standard) {
    self.defaults = defaults
    self.scope = scope
    hideCaughtUp =
      scope.offersHideCaughtUp && defaults.bool(forKey: PodcastShowGridDensity.hideCaughtUpKey)
    density = PodcastShowGridDensity.stored(defaults.string(forKey: scope.storageKey))
  }

  func setHideCaughtUp(_ value: Bool) {
    guard scope.offersHideCaughtUp, hideCaughtUp != value else { return }
    hideCaughtUp = value
    defaults.set(value, forKey: PodcastShowGridDensity.hideCaughtUpKey)
  }

  func set(_ density: PodcastShowGridDensity) {
    guard density != self.density else { return }
    self.density = density
    defaults.set(density.rawValue, forKey: scope.storageKey)
  }

  /// Whether the Episode Badges switch belongs beside this layout.
  var offersEpisodeBadges: Bool {
    PodcastShowsViewPresentation.episodeBadgeControlIsOffered(density: density, scope: scope)
  }
}
