import AppModel
import SwiftUI

/// Which surface `RootView` is showing. Each is a separate identity, so moving between them
/// crossfades; a graph rebuild that stays on the same surface does not.
nonisolated enum RootPresentationPhase: Hashable {
  case setup
  case loadingLibrary
  case noAccessibleLibrary
  case shell
  case removalPending

  init(
    presentation: NavigationModel.Presentation, isNoAccessibleLibrary: Bool, hasShellModels: Bool
  ) {
    switch presentation {
    case .setup: self = .setup
    case .removalPending: self = .removalPending
    case .podcastsOnly: self = .shell
    case .shell:
      if isNoAccessibleLibrary {
        self = .noAccessibleLibrary
      } else {
        self = hasShellModels ? .shell : .loadingLibrary
      }
    }
  }
}

nonisolated enum RootPresentationMotion {
  /// A crossfade. It carries no movement, so Reduce Motion keeps a short one rather than a cut.
  static func animation(reduceMotion: Bool) -> Animation {
    reduceMotion ? .easeInOut(duration: 0.15) : .smooth(duration: 0.35)
  }

  /// A fade whose outgoing surface stops taking touches as soon as it starts leaving, so a tap
  /// during the fade cannot land on a shell (or setup) that is being torn down.
  static var transition: AnyTransition {
    .opacity.combined(
      with: .modifier(
        active: RootPhaseHitTesting(isEnabled: false), identity: RootPhaseHitTesting(isEnabled: true)))
  }

  /// How long a loading state must persist before its placeholder shows, shared by the library
  /// handoff and Home. A library that arrives within it goes straight from setup to the shell
  /// without a "Loading your library…" flash, and a Home launch whose observations land promptly
  /// shows no spinner: Home's readiness barrier is all-or-nothing across up to eight sources, so
  /// crossing it is routine.
  static let loadingPlaceholderDelay: Duration = .milliseconds(350)
}

/// `allowsHitTesting` as a transition's two states. A Boolean does not interpolate, so the
/// outgoing view takes its `active` state, and stops taking touches, when its removal begins.
private struct RootPhaseHitTesting: ViewModifier {
  let isEnabled: Bool

  func body(content: Content) -> some View {
    content.allowsHitTesting(isEnabled)
  }
}
