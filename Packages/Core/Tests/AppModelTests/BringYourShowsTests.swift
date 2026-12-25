import Foundation
import Testing

@testable import AppModel

@Suite struct BringYourShowsPresentationTests {
  @Test func aFreshModeWithNoFollowsPresents() {
    #expect(
      BringYourShowsPresentation.shouldPresent(
        isPodcastsOnly: true, followedShowCount: 0, seenVersion: nil))
  }

  @Test("the connected app never onboards, whatever it follows or has seen")
  func theConnectedAppNeverPresents() {
    for follows in [0, 1, 12] {
      for seen in [nil, 0, BringYourShowsPresentation.currentVersion, 99] as [Int?] {
        #expect(
          BringYourShowsPresentation.shouldPresent(
            isPodcastsOnly: false, followedShowCount: follows, seenVersion: seen) == false)
      }
    }
  }

  @Test func followedShowsSuppressIt() {
    #expect(
      BringYourShowsPresentation.shouldPresent(
        isPodcastsOnly: true, followedShowCount: 1, seenVersion: nil) == false)
  }

  @Test func theSeenVersionSuppressesItUntilTheCopyChanges() {
    #expect(
      BringYourShowsPresentation.shouldPresent(
        isPodcastsOnly: true, followedShowCount: 0,
        seenVersion: BringYourShowsPresentation.currentVersion) == false)
    #expect(
      BringYourShowsPresentation.shouldPresent(
        isPodcastsOnly: true, followedShowCount: 0,
        seenVersion: BringYourShowsPresentation.currentVersion - 1))
  }

  @Test func theRowsAreTheFourWaysInOrderAndTheiCloudRowLeavesOnceOn() {
    #expect(
      BringYourShowsPresentation.rows(iCloudSyncEnabled: false)
        == [.addPodcast, .importOPML, .restoreBackup, .turnOnICloudSync])
    #expect(
      BringYourShowsPresentation.rows(iCloudSyncEnabled: true)
        == [.addPodcast, .importOPML, .restoreBackup])
  }

  @Test func thePrimaryActionExplainsBothWaysToFindAShow() {
    let action = BringYourShowsPresentation.Row.addPodcast
    #expect(action.title == "Find a Podcast")
    #expect(action.detail.contains("name"))
    #expect(action.detail.contains("feed link"))
  }

  @Test("the lede is exactly the introduction's no-server lede")
  func theLedeIsTheIntroductionsNoServerLede() {
    #expect(BringYourShowsPresentation.lede == PodcastIntroductionCopy.deviceLede)
    #expect(
      BringYourShowsPresentation.lede
        == PodcastIntroductionPresentation.lede(hasServerAccount: false))
  }

  @Test func homesEmptyStateReopensTheSheetOnlyInTheMode() {
    #expect(
      BringYourShowsPresentation.homeEmptyStateAction(isPodcastsOnly: true) == .bringYourShows)
    #expect(
      BringYourShowsPresentation.homeEmptyStateAction(isPodcastsOnly: false) == .addPodcast)
  }

  @Test("the introduction is suppressed in the mode even before this device has seen it")
  func theIntroductionIsSuppressedInTheMode() {
    #expect(
      PodcastIntroductionPresentation.shouldPresent(
        seenVersion: nil, nativeSubscriptionsEnabled: true, isSuppressed: true) == false)
    #expect(
      PodcastIntroductionPresentation.shouldPresent(
        seenVersion: nil, nativeSubscriptionsEnabled: true, isSuppressed: false))
  }
}

@Suite struct BringYourShowsPreferenceTests {
  @Test func theStorageKeyIsTheAgreedDeviceLocalKey() {
    #expect(BringYourShowsPreference.storageKey == "podcasts.bringYourShows.seenVersion")
  }

  private func defaults() throws -> (UserDefaults, String) {
    let name = "bring-your-shows-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defaults.removePersistentDomain(forName: name)
    return (defaults, name)
  }

  @Test func aFreshDeviceHasNoSeenVersion() throws {
    let (defaults, name) = try defaults()
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(BringYourShowsPreference(defaults: defaults).seenVersion() == nil)
  }

  @Test func markingRecordsTheCurrentVersion() throws {
    let (defaults, name) = try defaults()
    defer { defaults.removePersistentDomain(forName: name) }
    let preference = BringYourShowsPreference(defaults: defaults)

    preference.markSeen()

    #expect(preference.seenVersion() == BringYourShowsPresentation.currentVersion)
    #expect(
      BringYourShowsPresentation.shouldPresent(
        isPodcastsOnly: true, followedShowCount: 0, seenVersion: preference.seenVersion()) == false)
  }

  @Test func theMarkerIsVersionedRatherThanBoolean() throws {
    let (defaults, name) = try defaults()
    defer { defaults.removePersistentDomain(forName: name) }
    defaults.set(
      BringYourShowsPresentation.currentVersion - 1,
      forKey: BringYourShowsPreference.storageKey)

    #expect(
      BringYourShowsPresentation.shouldPresent(
        isPodcastsOnly: true, followedShowCount: 0,
        seenVersion: BringYourShowsPreference(defaults: defaults).seenVersion()))
  }
}
