import SwiftUI
import Testing

@testable import DesignSystem

@Suite("Player motion")
@MainActor
struct PlayerMotionTests {

  @Test("timeline readout transition animation is disabled under Reduce Motion")
  func timelineReadoutAnimationDisablesReduceMotion() {
    #expect(PlayerMotion.timelineReadoutAnimation(reduceMotion: true) == nil)
    #expect(PlayerMotion.timelineReadoutAnimation(reduceMotion: false) != nil)
  }

  @Test("timeline scrubbing animation is disabled under Reduce Motion")
  func timelineScrubbingAnimationDisablesReduceMotion() {
    #expect(PlayerMotion.timelineScrubbingAnimation(reduceMotion: true) == nil)
    #expect(PlayerMotion.timelineScrubbingAnimation(reduceMotion: false) != nil)
  }

  @Test("ambient adoption crossfade is disabled under Reduce Motion")
  func ambientAdoptionAnimationDisablesReduceMotion() {
    #expect(PlayerMotion.ambientAdoptionAnimation(reduceMotion: true) == nil)
    #expect(PlayerMotion.ambientAdoptionAnimation(reduceMotion: false) == .easeInOut(duration: 0.2))
  }

  @Test("readout swaps crossfade, and Reduce Motion lands them on the frame they change")
  func readoutSwapAnimationDisablesReduceMotion() {
    #expect(PlayerMotion.readoutSwapAnimation(reduceMotion: true) == nil)
    #expect(PlayerMotion.readoutSwapAnimation(reduceMotion: false) == .easeInOut(duration: 0.2))
  }

  @Test("numeric readouts roll their digits, and Reduce Motion keeps them still")
  func numericReadoutTransitionDisablesReduceMotion() {
    #expect(PlayerMotion.numericReadoutTransition(reduceMotion: true) == .identity)
    #expect(PlayerMotion.numericReadoutTransition(reduceMotion: false) == .numericText())
  }

  @Test("swapped symbols replace in place, and Reduce Motion swaps them without the effect")
  func symbolSwapTransitionDisablesReduceMotion() {
    #expect(PlayerMotion.symbolSwapTransition(reduceMotion: true) == .identity)
    #expect(PlayerMotion.symbolSwapTransition(reduceMotion: false) == .symbolEffect(.replace))
  }

  @Test("the status banner still fades under Reduce Motion, but never travels")
  func statusBannerMotionKeepsAFadeUnderReduceMotion() {
    #expect(PlayerMotion.statusBannerAnimation(reduceMotion: true) == .easeInOut(duration: 0.2))
    #expect(PlayerMotion.statusBannerAnimation(reduceMotion: false) == PlayerMotion.bannerPresentation)
  }

  @Test("the cover resizes with the banner, and Reduce Motion lands the new size at once")
  func coverResizeAnimationDisablesReduceMotion() {
    #expect(PlayerMotion.coverResizeAnimation(reduceMotion: true) == nil)
    #expect(PlayerMotion.coverResizeAnimation(reduceMotion: false) == PlayerMotion.bannerPresentation)
  }

  @Test("only a status banner arriving or leaving on a settled page resizes the cover with motion")
  func coverResizeAnimatesOnlyBannerVisibilityChanges() {
    // First layout: the page has never measured the banner, so the cover must not grow into place.
    #expect(PlayerMotion.animatesStatusBannerResize(oldHeight: nil, newHeight: 80) == false)
    #expect(PlayerMotion.animatesStatusBannerResize(oldHeight: 0, newHeight: 80))
    #expect(PlayerMotion.animatesStatusBannerResize(oldHeight: 80, newHeight: 0))
    // A banner that changes kind while staying up reflows its copy, not the page.
    #expect(PlayerMotion.animatesStatusBannerResize(oldHeight: 80, newHeight: 96) == false)
    #expect(PlayerMotion.animatesStatusBannerResize(oldHeight: 0, newHeight: 0) == false)
  }

  @Test("transient toasts slide under full motion and appear at once under Reduce Motion")
  func toastAnimationDisablesReduceMotion() {
    #expect(PlayerMotion.toastAnimation(reduceMotion: true) == nil)
    #expect(PlayerMotion.toastAnimation(reduceMotion: false) == .snappy(duration: 0.28, extraBounce: 0.08))
  }

  @Test("buffering activity is suppressed under Reduce Motion")
  func activityIndicationDisablesReduceMotion() {
    #expect(PlayerMotion.showsActivityEffect(isActive: true, reduceMotion: true) == false)
    #expect(PlayerMotion.showsActivityEffect(isActive: true, reduceMotion: false))
    #expect(PlayerMotion.showsActivityEffect(isActive: false, reduceMotion: false) == false)
  }
}
