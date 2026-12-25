import Testing

@testable import AppModel

@Suite struct AddFeedSheetPresentationTests {
  @Test func copyIsSourceNeutralAndFailuresAreDistinct() {
    #expect(AddFeedSheetPresentation.addressFieldPrompt.contains("link"))
    #expect(AddFeedSheetPresentation.addressFieldPrompt.contains("name"))
    // The idle state is where the field's two jobs are explained, so it names both.
    #expect(AddFeedSheetPresentation.idleMessage.contains("name"))
    #expect(AddFeedSheetPresentation.idleMessage.contains("link"))
    let messages = [
      AddFeedError.invalidAddress, .unreachable, .notAFeed, .noPublicFeed, .feedTooLarge,
      .feedUnavailable, .alreadyFollowing, .couldNotFollow,
    ].map(AddFeedSheetPresentation.message)
    #expect(Set(messages).count == messages.count)
    #expect(messages.allSatisfy { $0.contains("RSS") == false })
  }

  @Test func directoryDisclosureNamesAppleAndBothTriggers() {
    let copy = AddFeedSheetPresentation.directoryDisclosure
    #expect(copy.contains("Apple"))
    #expect(copy.localizedCaseInsensitiveContains("search"))
    #expect(copy.localizedCaseInsensitiveContains("browsing"))
  }

  @Test func directoryFollowFailuresNeverTalkAboutALinkTheUserDidNotPaste() {
    let failures: [AddFeedError] = [
      .invalidAddress, .unreachable, .notAFeed, .noPublicFeed, .feedTooLarge, .feedUnavailable,
      .couldNotFollow,
    ]
    let messages = failures.map(AddFeedSheetPresentation.directoryFollowMessage)
    #expect(messages.allSatisfy { $0.contains("link") == false })
    #expect(
      AddFeedSheetPresentation.directoryFollowMessage(for: .notAFeed)
        != AddFeedSheetPresentation.directoryFollowMessage(for: .unreachable))
  }

  /// "Try again" is only offered where trying again can succeed: an oversized, private or removed
  /// feed fails identically on every retry.
  @Test func onlyRetryableFailuresAskForAnotherTry() {
    let all: [AddFeedError] = [
      .invalidAddress, .unreachable, .notAFeed, .noPublicFeed, .feedTooLarge, .feedUnavailable,
      .alreadyFollowing, .couldNotFollow,
    ]
    #expect(all.filter(\.canRetry) == [.unreachable, .notAFeed, .couldNotFollow])
    for error in all where error != .alreadyFollowing {
      let message = AddFeedSheetPresentation.directoryFollowMessage(for: error)
      #expect(message.lowercased().contains("try again") == error.canRetry, "\(error): \(message)")
    }
    for error in [AddFeedError.feedTooLarge, .feedUnavailable] {
      let message = AddFeedSheetPresentation.directoryFollowMessage(for: error)
      #expect(message != AddFeedSheetPresentation.directoryFollowMessage(for: .notAFeed))
    }
  }

  @Test func directorySearchFailureDescribesTheSearchNotALinkOrTheConnection() {
    let message = AddFeedSheetPresentation.directorySearchMessage(for: .unreachable)
    #expect(message.contains("link") == false)
    #expect(message.contains("connection") == false)
    #expect(message.contains("search"))
    #expect(message.contains("feed address"))
  }

  @Test func followControlLabelsNameTheShowForVoiceOver() {
    #expect(AddFeedSheetPresentation.followAccessibilityLabel(title: "Show") == "Follow Show")
    #expect(
      AddFeedSheetPresentation.followingAccessibilityLabel(title: "Show") == "Following Show")
  }

  @Test func episodeCountPluralizes() {
    #expect(AddFeedSheetPresentation.episodeCountText(1) == "1 episode")
    #expect(AddFeedSheetPresentation.episodeCountText(2) == "2 episodes")
  }

  @Test func directoryMetadataJoinsGenreAndCount() {
    #expect(
      AddFeedSheetPresentation.directoryMetadataText(genre: "History", episodeCount: 1)
        == "History · 1 episode")
    #expect(AddFeedSheetPresentation.directoryMetadataText(genre: nil, episodeCount: 2) == "2 episodes")
    #expect(AddFeedSheetPresentation.directoryMetadataText(genre: "History", episodeCount: nil) == "History")
    #expect(AddFeedSheetPresentation.directoryMetadataText(genre: nil, episodeCount: nil) == nil)
  }

  @Test func embeddedCredentialNoticeNamesBothSafetyActions() {
    let notice = AddFeedSheetPresentation.extractedCredentialNotice
    #expect(notice.contains("removed from the link"))
    #expect(notice.contains("Keychain"))
  }
}
