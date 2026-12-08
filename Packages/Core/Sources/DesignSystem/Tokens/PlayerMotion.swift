import SwiftUI

/// Reduce-Motion-aware animation tokens for the expanded player.
public enum PlayerMotion {
  /// Timeline readouts keep the same fade timing when their conditional content swaps.
  public static func timelineReadoutAnimation(reduceMotion: Bool) -> Animation? {
    guard reduceMotion == false else { return nil }
    return .easeOut(duration: 0.15)
  }

  /// Short ease-out for timeline emphasis while a scrub begins or ends.
  public static func timelineScrubbingAnimation(reduceMotion: Bool) -> Animation? {
    guard reduceMotion == false else { return nil }
    return .easeOut(duration: 0.15)
  }

  /// Short opacity/scale feedback for the transient seek bubble; Reduce Motion removes it.
  public static func seekFeedbackAnimation(reduceMotion: Bool) -> Animation? {
    guard reduceMotion == false else { return nil }
    return .easeOut(duration: 0.15)
  }

  /// The ambient canvas crossfade for a palette that arrived after the page had already committed
  /// to a neutral for the incoming item. Matches the 200ms ease of a cover's cold completion, as
  /// both are work that finished after the first frame. Reduce Motion applies it immediately.
  ///
  /// Only the page's background interpolates; the ink and metadata ladder travel as environment
  /// values and land on the transaction boundary. That is fine: app appearance owns the canvas's
  /// light/dark mode, so a late adoption never flips polarity and the ink stays inside the same
  /// AA-clamped band.
  public static func ambientAdoptionAnimation(reduceMotion: Bool) -> Animation? {
    guard reduceMotion == false else { return nil }
    return .easeInOut(duration: 0.2)
  }

  /// A short crossfade for a secondary readout whose words change: the chapter label, the mini
  /// player's title and subtitle, and the quick actions' readouts. Scoped by the caller with
  /// `.animation(_:value:)` on the readout alone, so the transaction never reaches the scrubber or
  /// the transport, which keep their own.
  public static func readoutSwapAnimation(reduceMotion: Bool) -> Animation? {
    guard reduceMotion == false else { return nil }
    return .easeInOut(duration: 0.2)
  }

  /// Digits that roll rather than blink, for readouts that count (speed, the sleep countdown).
  /// Reduce Motion keeps them still: the roll is vertical travel.
  public static func numericReadoutTransition(reduceMotion: Bool) -> ContentTransition {
    reduceMotion ? .identity : .numericText()
  }

  /// A glyph that changes meaning in place (route, status, row indicator).
  public static func symbolSwapTransition(reduceMotion: Bool) -> ContentTransition {
    reduceMotion ? .identity : .symbolEffect(.replace)
  }

  /// The one curve for banners that join or leave the page: the status banner, and the toasts
  /// over the foot of the player.
  public static let bannerPresentation: Animation = .snappy(duration: 0.28, extraBounce: 0.08)

  /// The status banner arrives with the cover giving up its room in the same motion. It is a
  /// state the listener needs to notice, so Reduce Motion keeps a fade and drops only the travel.
  public static func statusBannerAnimation(reduceMotion: Bool) -> Animation? {
    reduceMotion ? .easeInOut(duration: 0.2) : bannerPresentation
  }

  /// How the status banner itself enters: grown from its top edge under full motion, faded in
  /// place under Reduce Motion.
  public static func statusBannerTransition(reduceMotion: Bool) -> AnyTransition {
    reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .top))
  }

  /// The cover's resize while the status banner arrives or leaves. A size change is movement, so
  /// Reduce Motion lands it at once and only the banner's fade remains.
  public static func coverResizeAnimation(reduceMotion: Bool) -> Animation? {
    reduceMotion ? nil : bannerPresentation
  }

  /// Whether a new status-banner height is the banner arriving or leaving on a page that has
  /// already laid out. The first measurement (`oldHeight == nil`) must land as is: a freshly
  /// presented player never visibly resizes its cover after its first pass. A banner that changes
  /// kind while it stays up is not a visibility change either.
  public static func animatesStatusBannerResize(oldHeight: CGFloat?, newHeight: CGFloat) -> Bool {
    guard let oldHeight else { return false }
    return (oldHeight > 0) != (newHeight > 0)
  }

  /// The toasts over the foot of the expanded player (sleep-timer restart, bookmark saved).
  public static func toastAnimation(reduceMotion: Bool) -> Animation? {
    reduceMotion ? nil : bannerPresentation
  }

  /// The toasts slide up from the foot of the page; Reduce Motion fades them in place.
  public static func toastTransition(reduceMotion: Bool) -> AnyTransition {
    reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity)
  }

  /// Whether a glyph that stands for work in progress (buffering, recovering) runs its activity
  /// effect. Indefinite motion, so Reduce Motion holds it still.
  public static func showsActivityEffect(isActive: Bool, reduceMotion: Bool) -> Bool {
    isActive && reduceMotion == false
  }
}
