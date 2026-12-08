import CoreGraphics
import SwiftUI

/// The expanded player's geometry and rendering contract, apart from SwiftUI modifiers so it is
/// testable. Presentation, gesture arbitration and dismissal belong to the UIKit transition
/// (`PlayerTransitionController`, `PlayerPresentationController`, `PlayerDismissInteractor`,
/// driven by `PlayerDismissalPolicy`). The static lets are a design record; a test asserting a
/// constant equals its own literal is a change detector, so do not add one.
enum ExpandedPlayerHostPresentation {
  nonisolated enum Extent: Equatable {
    case fullBleed
    case safeArea
  }

  nonisolated enum ScreenCoverage: Equatable {
    case insetBelowStatusBar
    case coversScreenIncludingBars
  }

  nonisolated enum BackgroundOwner: Equatable {
    case pageContent
    case presentationBackground
  }

  /// What fills the cover behind the page. The page is opaque, so this is only seen once a dismiss
  /// drag has pulled the page off the top edge. A cover's own backdrop is black there, which reads
  /// as the app having gone away. A clear presentation background keeps the presenter (the shell
  /// the user came from) visible under the whole gesture, as the system media players do.
  nonisolated enum Backdrop: Equatable {
    case opaque
    case transparentShowingPresenter
  }

  /// How far the player's dark treatment reaches.
  nonisolated enum ColorSchemeScope: Equatable {
    /// A presentation preference that would affect the whole presentation. Unused by the player,
    /// because UIKit owns the status bar for the whole presentation.
    case wholePresentation
    /// `environment(\.colorScheme, ...)`, which reaches only the player's own content and the
    /// sheets it raises.
    case pageContent
  }

  static let backgroundExtent: Extent = .fullBleed
  static let contentExtent: Extent = .safeArea
  static let screenCoverage: ScreenCoverage = .coversScreenIncludingBars
  static let backgroundOwner: BackgroundOwner = .pageContent
  static let backdrop: Backdrop = .transparentShowingPresenter
  /// The player's dark treatment reaches only its own content and the sheets it raises. The
  /// hosting controller's `preferredStatusBarStyle` owns the status bar for the whole presentation
  /// rather than a SwiftUI presentation preference.
  static let colorSchemeScope: ColorSchemeScope = .pageContent

  /// Fallback in-motion corner radius, roughly a current iPhone's. Normally measured from the
  /// window by `PlayerDisplayCornerRadius`; this applies only with no window or an unusable
  /// measurement. Transition only: at rest the bezel clips, and a radius off the device's would
  /// show wedges of the shell through the corners.
  static let inMotionCornerRadius: CGFloat = 48

  /// How far the shell behind the player is dimmed while covered. Never seen at rest; on pull-down
  /// the revealed shell starts dimmed and returns to full brightness as the page clears it. Kept
  /// subtle: a system-sheet strength dim would make the shell look disabled mid-dismiss.
  static let presenterDimOpacity: CGFloat = 0.25

  /// How long a non-interactive slide collapse takes (`NavigationModel.PlayerCollapseStyle.slide`).
  /// Close to the system media players' own, with an eased curve in `PlayerTransitionAnimator`; a
  /// shorter critically damped spring has the page off screen before the eye registers it.
  static let slideDuration: TimeInterval = 0.48

  /// How long a dissolve collapse takes (`NavigationModel.PlayerCollapseStyle.dissolve`). Shorter
  /// than the slide: nothing travels, so the same duration would read as a hang.
  static let dissolveDuration: TimeInterval = 0.30

  /// Where a dissolving page's scale ends. Small enough that the page never reads as a card
  /// floating over the shell, large enough that the fade has a direction (the page settles into
  /// the one beneath it). Reduce Motion drops the scale.
  static let dissolveEndScale: CGFloat = 0.96

  // MARK: Collapsing into the mini player (starting values, tuned on device)

  /// How long a collapse into the mini player takes when nothing is carrying it: Close, and every
  /// other non-interactive collapse. A critically damped spring, since the panel lands on a target
  /// rather than leaving through an edge. Long because such a spring covers nine tenths of its
  /// travel in the first two fifths of its time, so the length is spent on the watched settle.
  static let morphDuration: TimeInterval = 0.55
  /// How long the morph takes after a drag is released past the threshold. Shorter than a button
  /// close and slightly under-damped, so the panel reads as thrown into the bar.
  static let morphReleaseDuration: TimeInterval = 0.50
  static let morphReleaseDampingRatio: CGFloat = 0.85
  /// The release velocity is normalised to the panel's vertical travel and capped here, so a hard
  /// flick from near the bottom cannot launch the spring through the bar.
  static let morphVelocityCap: CGFloat = 6
  /// The flying cover's position is sprung more loosely than the panel, so it dips a few percent
  /// of its travel past its place in the bar and drifts back. Position only: a size sprung this
  /// loosely would shrink below the bar's cover and grow again.
  static let morphCoverDampingRatio: CGFloat = 0.7
  /// The panel's height starts this share of the morph after its top edge, so the panel reaches
  /// the bar still tall and settles onto it. That gives the cover's dip room to show; without it
  /// the cover would leave the bottom of the glass.
  static let morphHeightLagFraction: Double = 0.18
  /// The share of the morph over which the page fades to the panel's veil.
  static let morphPageFadeFraction: Double = 0.45
  /// The collapse's veil: a flat tint that lets what is behind it read through, near the bar's
  /// glass in weight so fading it out over that glass shows no step.
  static let morphCloseVeilColor = UIColor { traits in
    traits.userInterfaceStyle == .dark
      ? UIColor(white: 0.5, alpha: 0.28) : UIColor(white: 0.97, alpha: 0.6)
  }
  /// The closing share of the morph over which the veil fades out over the bar's own glass.
  static let morphBarRevealFraction: Double = 0.30
  /// The bar's label rides the panel's top edge, fading in over `morphBarLabelFadeFraction` of the
  /// morph after `morphBarLabelFadeDelayFraction` has passed: late enough to clear the status bar,
  /// early enough that the panel is never blank glass.
  static let morphBarLabelFadeDelayFraction: Double = 0.10
  static let morphBarLabelFadeFraction: Double = 0.25
  /// How far from the end the carried label gives way to the bar's own content, in one step. Late,
  /// because the two match only once the spring has all but come to rest.
  static let morphBarLabelHandOffFraction: Double = 0.08
  /// The bar's anchor reports its content frame, which sits slightly outside the system's glass
  /// capsule. The panel lands this far inside it.
  static let morphBarInset: CGFloat = 1
  /// The page's cover and the bar's cover corner radii, and the bar cover's rim, which the flying
  /// cover travels between.
  static let morphPageCoverCornerRadius: CGFloat = 18
  static let morphBarCoverCornerRadius: CGFloat = 8
  static let morphBarCoverRimWidth: CGFloat = 0.5
  static let morphBarCoverRimOpacity: CGFloat = 0.14

  // MARK: Opening out of the mini player (starting values, tuned on device)

  /// How long the page takes to grow out of the bar, critically damped. The panel travels the
  /// bar's height and widens at once, so it needs longer than a slide.
  static let morphOpenDuration: TimeInterval = 0.50
  /// The page fades in over `morphOpenPageFadeDurationFraction` of the open, after
  /// `morphOpenPageFadeDelayFraction` has passed. The page's canvas is its own background, so this
  /// one fade is the cross-fade from glass to the page's colour; a later start lets the glass read
  /// as the thing growing.
  static let morphOpenPageFadeDelayFraction: Double = 0.2
  static let morphOpenPageFadeDurationFraction: Double = 0.5
  /// The dismiss handle is held back until this share of the open has passed, then fades in on
  /// its own short curve, so it never shows through the pill as a stray line.
  static let morphOpenHandleDelayFraction: Double = 0.35
  static let morphOpenHandleFadeDuration: TimeInterval = 0.25
  /// The cross-fade from the bar's thumbnail to the page's cover when it is prepared mid-flight:
  /// short enough to finish while the cover is still small, long enough not to read as a cut.
  static let morphOpenCoverSwapDuration: TimeInterval = 0.12
  /// How long the page cover's shadow takes to fade in once an open's cover has landed. The cover
  /// itself returns at once (the flying copy is the same picture in the same place); only the
  /// shadow is new.
  static let morphOpenCoverShadowFadeDuration: TimeInterval = 0.25
}
