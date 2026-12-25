import AppModel
import SwiftUI
import Testing

@testable import Whirr

@Suite("Root presentation hand-off")
struct RootPresentationMotionTests {

  @Test("each root surface is its own phase, so changing surface crossfades")
  func phasesFollowTheRootSurface() {
    #expect(
      RootPresentationPhase(presentation: .setup, isNoAccessibleLibrary: false, hasShellModels: false)
        == .setup)
    #expect(
      RootPresentationPhase(presentation: .shell, isNoAccessibleLibrary: false, hasShellModels: false)
        == .loadingLibrary)
    #expect(
      RootPresentationPhase(presentation: .shell, isNoAccessibleLibrary: false, hasShellModels: true)
        == .shell)
    #expect(
      RootPresentationPhase(presentation: .shell, isNoAccessibleLibrary: true, hasShellModels: true)
        == .noAccessibleLibrary)
    #expect(
      RootPresentationPhase(
        presentation: .removalPending, isNoAccessibleLibrary: false, hasShellModels: true)
        == .removalPending)
    // Setup fades into the podcasts-only surface exactly as it fades into the connected shell.
    #expect(
      RootPresentationPhase(
        presentation: .podcastsOnly, isNoAccessibleLibrary: false, hasShellModels: false)
        == .shell)
  }

  @Test("the hand-off is a fade in both settings, shorter under Reduce Motion")
  func handOffFadesAndShortensUnderReduceMotion() {
    #expect(RootPresentationMotion.animation(reduceMotion: false) == .smooth(duration: 0.35))
    #expect(RootPresentationMotion.animation(reduceMotion: true) == .easeInOut(duration: 0.15))
  }
}
