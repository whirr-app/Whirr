import AppModel
import Testing

@testable import Whirr

@MainActor
@Suite("No-library recovery presentation")
struct NoAccessibleLibraryPresentationTests {

  @Test("the no-library recovery state exposes library choice only when an accessible row remains")
  func activeStateOffersTheApplicableRecoveryActions() {
    #expect(
      NoAccessibleLibraryViewPresentation.actions(isNoAccessibleLibrary: true, canChooseLibraries: true)
        == [.retry, .chooseLibraries, .signOut])
    #expect(
      NoAccessibleLibraryViewPresentation.actions(isNoAccessibleLibrary: true, canChooseLibraries: false)
        == [.retry, .signOut])
    #expect(
      NoAccessibleLibraryViewPresentation.actions(isNoAccessibleLibrary: false, canChooseLibraries: true)
        .isEmpty)
  }
}

@Suite("No-library recovery button presentation")
struct NoAccessibleLibraryButtonPresentationTests {

  @Test("progress shows inside the button that started the work, and nowhere else")
  func progressBelongsToThePressedButton() {
    typealias Presentation = NoAccessibleLibraryViewPresentation
    #expect(Presentation.progressAction(isRetrying: false, isSigningOut: false) == nil)
    #expect(Presentation.progressAction(isRetrying: true, isSigningOut: false) == .retry)
    #expect(Presentation.progressAction(isRetrying: false, isSigningOut: true) == .signOut)
  }

  @Test("retry leads as the one prominent action")
  func retryIsTheProminentAction() {
    #expect(NoAccessibleLibraryViewPresentation.isProminent(.retry))
    #expect(NoAccessibleLibraryViewPresentation.isProminent(.chooseLibraries) == false)
    #expect(NoAccessibleLibraryViewPresentation.isProminent(.signOut) == false)
  }
}
