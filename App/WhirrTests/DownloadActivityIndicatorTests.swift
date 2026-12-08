import AppModel
import Testing

@testable import Whirr

/// The shell's download indicator copy. Which downloads hold the ring up, and its percent, are
/// `DownloadActivitySummary`'s and covered in Core.
@Suite("Download activity indicator")
@MainActor
struct DownloadActivityIndicatorTests {
  @Test("VoiceOver hears how many books and episodes and how far along")
  func accessibilityLabelCountsBothKinds() {
    #expect(
      DownloadActivityPresentation.accessibilityLabel(
        .init(bookCount: 1, episodeCount: 0, percent: 45)) == "Downloading 1 book, 45%")
    #expect(
      DownloadActivityPresentation.accessibilityLabel(
        .init(bookCount: 0, episodeCount: 3, percent: 0)) == "Downloading 3 episodes, 0%")
    #expect(
      DownloadActivityPresentation.accessibilityLabel(
        .init(bookCount: 2, episodeCount: 1, percent: 30))
        == "Downloading 2 books and 1 episode, 30%")
  }
}
