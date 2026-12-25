import AppModel
import Persistence
import SwiftUI
import SyncEngine

nonisolated enum SettingsSection: CaseIterable, Equatable {
  case appearance
  /// The rows that push a sub-screen, in one group. No header: each row's label already names its
  /// destination, and iOS's own Settings groups such rows without one.
  case destinations
  case about

  /// `nil` renders the group with no header and no extra top padding.
  var header: String? {
    switch self {
    case .appearance: return "Appearance"
    case .destinations: return nil
    case .about: return nil
    }
  }
}

/// One pushed destination in the root Settings list, in display order. Home is first because the
/// tab it configures is the one the app opens on.
nonisolated enum SettingsDestination: CaseIterable, Equatable {
  case homeScreen
  case playback
  /// Device-side podcast auto-download defaults and the per-show override list. Separate from
  /// `.downloads` because it configures a policy (what to fetch automatically), not manual-download
  /// opt-ins.
  case podcasts
  /// Podcast ad skipping. A root row rather than a group on Playback: it transcribes downloaded
  /// episodes in the background, so its state and battery cost belong where they can be seen, and
  /// it applies only to podcasts. Hidden on a phone without an English recogniser.
  case reduceAds
  /// The manual-download opt-ins, the storage ceiling, and the two management screens.
  case downloads
  /// Watch companion setup, and what is on the Watch. Above Libraries because it is visited far
  /// more often than the library set is changed. Podcasts-only draws it too, for the episodes the
  /// phone sends (ADR 0022).
  case appleWatch
  /// The device-local included-library set, based on reconciled library rows rather than the
  /// profile's all-access sentinel.
  case libraries
  /// The server/account identity, durable library projection, live connection state, and the
  /// Log Out action, an infrequent action that belongs beside the account it removes.
  case serverAccount
  /// Podcasts-only's one server-facing row: setting up Audiobookshelf later. Last, because it is
  /// the step that leaves the mode rather than one of the mode's own settings.
  case audiobookshelf
}

/// The mode Settings is drawn for. The podcasts-only shell has no server, account, library set,
/// Watch account link or connected Home, and offers connecting a server in their place.
nonisolated enum SettingsMode: Equatable, Sendable {
  case connected
  case podcastsOnly

  init(presentation: NavigationModel.Presentation) {
    self = presentation == .podcastsOnly ? .podcastsOnly : .connected
  }
}

/// A control inside a Settings sub-screen that the podcasts-only mode hides: each needs a server,
/// an account or a book library. Every other control is drawn in both modes.
nonisolated enum SettingsScreenControl: CaseIterable, Equatable {
  // Settings › Podcasts
  case nativeSubscriptionsToggle
  // Settings › Playback
  case pickUpOffer
  // Settings › Downloads
  case downloadNextInSeries
  case resolutionCenter
}

nonisolated enum SettingsViewPresentation {
  enum ColorSchemeScope: Equatable {
    case presentationPreference
    case contentEnvironment
  }

  /// Whether the root Podcasts row is tappable. Uses the same positive-evidence gate that hides the
  /// Podcasts tab (`RootModel.hasIncludedPodcastLibrary`). A `nil` snapshot means the selection
  /// is still loading, and the row must never grey out on missing evidence.
  static func isPodcastsDestinationEnabled(
    snapshot: LibrarySelectionSnapshot?, nativeSubscriptionsEnabled: Bool = false
  ) -> Bool {
    (snapshot?.hasIncludedPodcastLibrary ?? true) || nativeSubscriptionsEnabled
  }

  /// Whether a destination row is drawn. Only the connected app has a library set, a server
  /// account and a Home to configure; a device with no server has none of them and connects one
  /// from the row the mode adds last. Apple Watch is in both: received episodes need no account.
  static func isShown(_ destination: SettingsDestination, mode: SettingsMode) -> Bool {
    switch destination {
    case .homeScreen, .libraries, .serverAccount:
      mode == .connected
    case .audiobookshelf:
      mode == .podcastsOnly
    case .playback, .podcasts, .reduceAds, .downloads, .appleWatch:
      true
    }
  }

  /// The root destinations group's footer: only beneath the podcasts-only Connect a Server row,
  /// which is drawn only when a setup flow can be presented.
  static func destinationsFooter(mode: SettingsMode, canConnectServer: Bool) -> String? {
    mode == .podcastsOnly && canConnectServer ? SettingsCopy.connectServerFooter : nil
  }

  /// Whether a sub-screen control is drawn. The podcasts-only composition holds native
  /// subscriptions on, and Pick Up Offer, Download Next in Series and the Resolution Center are
  /// book- or server-side only.
  static func isShown(_ control: SettingsScreenControl, mode: SettingsMode) -> Bool {
    mode == .connected
  }

  /// Keep appearance changes below the sheet host. Publishing a `preferredColorScheme` upward
  /// makes the host remove and re-resolve that preference when an interactive dismissal commits,
  /// which interrupts the system's in-flight swipe animation.
  static let colorSchemeScope: ColorSchemeScope = .contentEnvironment

}

nonisolated enum SettingsMotion {
  /// A Settings screen's swap between loading, failed and loaded sections. The Form's own section
  /// insertion slides rows, so Reduce Motion takes the plain swap.
  static func contentSwapAnimation(reduceMotion: Bool) -> Animation? {
    reduceMotion ? nil : .smooth(duration: 0.3)
  }

  /// A row's one-line explanation wraps at accessibility text sizes rather than truncating to a
  /// word or two.
  static func detailLineLimit(isAccessibilitySize: Bool) -> Int? {
    isAccessibilitySize ? nil : 1
  }
}
