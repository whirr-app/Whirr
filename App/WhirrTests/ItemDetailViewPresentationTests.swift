import Foundation
import SwiftUI
import Testing

@testable import Whirr

@Suite("Item detail sheet presentation")
struct ItemDetailViewPresentationTests {
  @Test("the regular book card supplies its own height after a fitted episode sheet")
  @MainActor
  func bookCardHasIndependentHeight() throws {
    let card = ItemDetailCardSheet { ScrollView { Text("Book") } }
    // Ask for the vertical ideal size as the fitted presentation does.
    let host = UIHostingController(rootView: card.fixedSize(horizontal: false, vertical: true))
    let proposal = CGSize(width: 620, height: 518)
    #expect(host.sizeThatFits(in: proposal).height == 700)
    #expect(UIHostingController(rootView: card).sizeThatFits(in: proposal).height <= proposal.height)

    let text = try ViewSourceScan.executableText(declaring: "ItemDetailCardSheet")
    #expect(text.contains(".presentationSizing(.form.fitted(horizontal: false, vertical: true))"))
  }

  /// The Duration row and the "m left" beside the bar describe the same seconds: 230 s read as
  /// "3m" beside "4m left" before any listening. Both round to the nearest minute.
  @Test("the duration rounds to the nearest minute, as the remainder does")
  func durationRoundsLikeTheRemainder() {
    #expect(ItemDetailViewPresentation.formattedDuration(230) == "4m")
    #expect(ItemDetailViewPresentation.formattedDuration(209) == "3m")
    #expect(ItemDetailViewPresentation.formattedDuration(7_170) == "2h")
    #expect(ItemDetailViewPresentation.formattedDuration(26_760) == "7h 26m")
  }

  @Test("chapter and history sheets share the same width policy")
  func chapterAndHistorySheetsShareTheSameWidthPolicy() {
    let sizeClasses: [UserInterfaceSizeClass?] = [.compact, .regular, nil]
    for sizeClass in sizeClasses {
      let expected: SheetViewPresentation.Mode =
        sizeClass == .regular ? .regularForm : .compactDetents
      #expect(
        SheetViewPresentation.mode(for: sizeClass, role: .form) == expected,
        Comment(rawValue: "size class: \(String(describing: sizeClass))"))
    }
  }

  @Test("the overflow menu learns which medium has moved")
  func mediumProgressFollowsThePlayheadAndTheReader() {
    let listened = ItemDetailViewPresentation.mediumProgress(
      listeningSeconds: 600, readAffordance: .read)
    #expect(listened.listening == true && listened.reading == false)
    let read = ItemDetailViewPresentation.mediumProgress(
      listeningSeconds: 0, readAffordance: .continueReading(percent: 40))
    #expect(read.listening == false && read.reading == true)
    let unresolved = ItemDetailViewPresentation.mediumProgress(
      listeningSeconds: 0, readAffordance: .downloading(progress: 0.5))
    #expect(unresolved.reading == nil)
  }
}
