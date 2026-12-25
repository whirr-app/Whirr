import AppModel
import Foundation
import Testing

@testable import Whirr

/// A marker with the two shapes the host models read. Tests run on the main actor; the unchecked
/// conformance only satisfies the protocol's `Sendable` requirement.
private final class MarkerSpy: BringYourShowsMarking, PodcastIntroductionMarking,
  @unchecked Sendable
{
  var seen: Int?
  var markSeenCount = 0

  func seenVersion() -> Int? { seen }

  func markSeen() {
    seen = BringYourShowsPresentation.currentVersion
    markSeenCount += 1
  }
}

@MainActor
@Suite struct BringYourShowsHostTests {
  private func host(
    isPodcastsOnly: Bool = true, seen: Int? = nil,
    marker: MarkerSpy = MarkerSpy(), introduction: MarkerSpy = MarkerSpy()
  ) -> BringYourShowsHostModel {
    marker.seen = seen
    return BringYourShowsHostModel(
      isPodcastsOnly: isPodcastsOnly, marker: marker, introduction: introduction)
  }

  @Test func firstAppearanceInTheModeWithNoFollowsPresentsOnce() {
    let marker = MarkerSpy()
    let introduction = MarkerSpy()
    let host = host(marker: marker, introduction: introduction)

    host.onAppear(followedShowCount: 0)

    #expect(host.isPresented)
    #expect(introduction.seen == BringYourShowsPresentation.currentVersion)
    // Showing the sheet is the introduction's sight; the sheet's own marker waits for dismissal.
    #expect(marker.seen == nil)

    host.onAppear(followedShowCount: 0)
    #expect(host.isPresented)
  }

  @Test func theConnectedAppNeverPresents() {
    let marker = MarkerSpy()
    let introduction = MarkerSpy()
    let host = host(isPodcastsOnly: false, marker: marker, introduction: introduction)

    host.onAppear(followedShowCount: 0)

    #expect(host.isPresented == false)
    #expect(marker.markSeenCount == 0)
    #expect(introduction.markSeenCount == 0)
  }

  @Test func aFollowedShowSuppressesIt() {
    let host = host()
    host.onAppear(followedShowCount: 1)
    #expect(host.isPresented == false)
  }

  @Test func itWaitsForTheFollowedShowsToLoad() {
    let marker = MarkerSpy()
    let host = host(marker: marker)

    host.onAppear(followedShowCount: nil)
    #expect(host.isPresented == false)

    // The loaded collection turns out to be empty, so the first entry now presents.
    host.onAppear(followedShowCount: 0)
    #expect(host.isPresented)
  }

  @Test func aSeenMarkerSuppressesItOnALaterLaunch() {
    let introduction = MarkerSpy()
    let host = host(seen: BringYourShowsPresentation.currentVersion, introduction: introduction)

    host.onAppear(followedShowCount: 0)

    #expect(host.isPresented == false)
    #expect(introduction.markSeenCount == 0)
  }

  @Test func dismissingMarksBothSheetsSeen() {
    let marker = MarkerSpy()
    let introduction = MarkerSpy()
    let host = host(marker: marker, introduction: introduction)
    host.onAppear(followedShowCount: 0)

    host.dismiss()
    host.sheetDismissed()

    #expect(host.isPresented == false)
    #expect(marker.seen == BringYourShowsPresentation.currentVersion)
    #expect(introduction.seen == BringYourShowsPresentation.currentVersion)
  }

  @Test func aSwipeAlsoMarksTheSheetSeen() {
    let marker = MarkerSpy()
    let host = host(marker: marker)
    host.onAppear(followedShowCount: 0)

    // An interactive dismissal writes the binding false before `onDismiss` runs.
    host.isPresented = false
    host.sheetDismissed()

    #expect(marker.seen == BringYourShowsPresentation.currentVersion)
  }

  @Test func homeReopensItAfterTheFirstEntryWasDismissed() {
    let host = host()
    host.onAppear(followedShowCount: 0)
    host.dismiss()
    host.sheetDismissed()

    host.openFromHome()

    #expect(host.isPresented)
  }

  @Test func homesEmptyStateIsInertInTheConnectedApp() {
    let host = host(isPodcastsOnly: false)
    host.openFromHome()
    #expect(host.isPresented == false)
  }

  @Test func theAddPodcastRowWaitsForDismissalBeforeOpeningItsSheet() {
    var opened = false
    let host = host()
    host.onAppear(followedShowCount: 0)

    host.dismiss(then: { opened = true })

    #expect(opened == false)
    host.sheetDismissed()
    #expect(opened)
  }
}
