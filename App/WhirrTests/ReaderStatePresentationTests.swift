import AppModel
import Testing

@testable import Whirr

@Suite("Reader state presentation")
struct ReaderStatePresentationTests {
  private func resolve(
    _ state: ReaderModel.State, message: String? = nil, indicatorVisible: Bool = true,
    canResume: Bool = false, canRetry: Bool = false
  ) -> ReaderStatePresentation {
    ReaderStatePresentation.resolve(
      state: state, errorMessage: message, isOpeningIndicatorVisible: indicatorVisible,
      canResumeDownload: canResume, canRetryDownload: canRetry)
  }

  @Test("opening waits for the reveal threshold before it shows a spinner")
  func openingHonoursRevealThreshold() {
    #expect(resolve(.opening, indicatorVisible: false) == .none)
    #expect(resolve(.idle, indicatorVisible: true) == .progress(label: "Opening book…", fraction: nil))
  }

  @Test("downloading is a determinate bar")
  func downloadingIsDeterminate() {
    #expect(resolve(.downloading(progress: 0.4)) == .progress(label: "Downloading book…", fraction: 0.4))
  }

  @Test("a held download gives its reason with a title and offers Resume only when it can")
  func heldDownloadExplainsAndOffersResume() {
    let held = resolve(.downloadHeld(reason: .waitingForWiFi), message: "Waiting", canResume: true)
    #expect(
      held
        == .message(
          systemImage: "pause.circle", title: "Download Paused", message: "Waiting",
          action: .resumeDownload))
    let stuck = resolve(.downloadHeld(reason: .paused), message: "Paused", canResume: false)
    #expect(stuck.action == nil)
  }

  @Test("failures carry an icon, a title, the model's message, and Download Again when allowed")
  func failuresAreFullStates() {
    let failed = resolve(.recoverableError, message: ReaderCopy.downloadFailed, canRetry: true)
    #expect(
      failed
        == .message(
          systemImage: "exclamationmark.triangle", title: "Couldn't Open Book",
          message: ReaderCopy.downloadFailed, action: .retryDownload))
    #expect(resolve(.drmProtected, canRetry: false).action == nil)
    #expect(resolve(.drmProtected).title == "Protected Book")
    // A missing message falls back to copy rather than a blank line.
    #expect(resolve(.unopenable).messageText == "The book cannot be opened.")
    #expect(resolve(.unavailable).messageText == ReaderCopy.noEpub)
  }

  @Test("the identity check is work in progress, not a failure")
  func identityCheckIsProgress() {
    #expect(
      resolve(.unavailable, message: ReaderCopy.ebookIdentityNotFetched)
        == .progress(label: ReaderCopy.ebookIdentityNotFetched, fraction: nil))
  }

  @Test("moving between two different messages changes the layout key, so they crossfade")
  func distinctMessagesHaveDistinctLayoutKeys() {
    let held = resolve(.downloadHeld(reason: .paused), message: "Paused")
    let failed = resolve(.recoverableError, message: ReaderCopy.downloadFailed)
    #expect(held.layoutKey != failed.layoutKey)
    // A download bar that moves keeps its key, so the transition does not re-run every tick.
    #expect(
      resolve(.downloading(progress: 0.1)).layoutKey == resolve(.downloading(progress: 0.2)).layoutKey)
  }

  @Test("reading draws nothing")
  func readingDrawsNothing() {
    #expect(resolve(.reading) == .none)
  }
}
