import AppModel
import Persistence
import Testing

@testable import Whirr

@Suite("Smart list selection policy")
struct SmartListSelectionPolicyTests {
  private typealias Policy = SmartListSelectionPolicy

  private func subject(
    _ status: SmartListEpisodeStatus = .unplayed, saved: Bool = false,
    presence: ItemDownloadPresence = .none, upNext: Bool = true
  ) -> Policy.Subject {
    Policy.Subject(status: status, isSaved: saved, presence: presence, offersAddToUpNext: upNext)
  }

  // MARK: - Eligibility

  @Test("Download takes only an episode with no download row, once presence resolves")
  func downloadEligibility() {
    #expect(Policy.accepts(.download, subject(), isPresenceResolved: true))
    #expect(Policy.accepts(.download, subject(), isPresenceResolved: false) == false)
    for presence in [ItemDownloadPresence.partial, .completed, .deleting] {
      #expect(Policy.accepts(.download, subject(presence: presence), isPresenceResolved: true) == false)
    }
  }

  @Test("Remove Download takes any download row that is not already being deleted")
  func removeDownloadEligibility() {
    #expect(Policy.accepts(.removeDownload, subject(presence: .completed), isPresenceResolved: true))
    #expect(Policy.accepts(.removeDownload, subject(presence: .partial), isPresenceResolved: true))
    #expect(Policy.accepts(.removeDownload, subject(presence: .deleting), isPresenceResolved: true) == false)
    #expect(Policy.accepts(.removeDownload, subject(), isPresenceResolved: true) == false)
  }

  @Test("played takes the unfinished, unplayed takes the finished or started")
  func progressEligibility() {
    #expect(Policy.accepts(.markAsPlayed, subject(.unplayed), isPresenceResolved: true))
    #expect(Policy.accepts(.markAsPlayed, subject(.inProgress), isPresenceResolved: true))
    #expect(Policy.accepts(.markAsPlayed, subject(.played), isPresenceResolved: true) == false)
    #expect(Policy.accepts(.markAsUnplayed, subject(.played), isPresenceResolved: true))
    #expect(Policy.accepts(.markAsUnplayed, subject(.inProgress), isPresenceResolved: true))
    #expect(Policy.accepts(.markAsUnplayed, subject(.unplayed), isPresenceResolved: true) == false)
  }

  @Test("Up Next, Save for Later and Hide")
  func otherEligibility() {
    #expect(Policy.accepts(.addToUpNext, subject(upNext: true), isPresenceResolved: true))
    #expect(Policy.accepts(.addToUpNext, subject(upNext: false), isPresenceResolved: true) == false)
    #expect(Policy.accepts(.saveForLater, subject(saved: false), isPresenceResolved: true))
    #expect(Policy.accepts(.saveForLater, subject(saved: true), isPresenceResolved: true) == false)
    #expect(Policy.accepts(.hide, subject(.played, saved: true), isPresenceResolved: false))
  }

  @Test("the toolbar offers Finished while any is unfinished, Reset once all are finished")
  func playedUnplayedSplit() {
    #expect(Policy.progressAction(for: []) == .markAsPlayed)
    #expect(Policy.progressAction(for: [.played, .inProgress]) == .markAsPlayed)
    #expect(Policy.progressAction(for: [.played, .unplayed]) == .markAsPlayed)
    #expect(Policy.progressAction(for: [.played, .played]) == .markAsUnplayed)
  }

  @Test("every action but Hide maps to an ItemActionsModel batch")
  func batchActions() {
    #expect(SmartListSelectionAction.download.batchAction == .download)
    #expect(SmartListSelectionAction.removeDownload.batchAction == .removeDownload)
    #expect(SmartListSelectionAction.markAsPlayed.batchAction == .markAsFinished)
    #expect(SmartListSelectionAction.markAsUnplayed.batchAction == .resetProgress)
    #expect(SmartListSelectionAction.addToUpNext.batchAction == .addToUpNext)
    #expect(SmartListSelectionAction.saveForLater.batchAction == .saveForLater)
    #expect(SmartListSelectionAction.hide.batchAction == nil)
  }

  // MARK: - Confirmation

  @Test("confirmation follows the Library's rule per action")
  func confirmationRule() {
    for count in [1, 9, 10, 50] {
      #expect(Policy.requiresConfirmation(.removeDownload, count: count))
      #expect(Policy.requiresConfirmation(.markAsUnplayed, count: count))
      #expect(Policy.requiresConfirmation(.saveForLater, count: count) == false)
      #expect(Policy.requiresConfirmation(.hide, count: count) == false)
      for action in [SmartListSelectionAction.download, .markAsPlayed, .addToUpNext] {
        #expect(Policy.requiresConfirmation(action, count: count) == (count >= 10))
      }
    }
  }

  @Test("confirmation copy names the count")
  func confirmationCopy() {
    #expect(
      Policy.confirmationMessage(.removeDownload, count: 3)
        == "Remove downloads for 3 selected episodes from this device?")
    #expect(Policy.confirmationMessage(.download, count: 1) == "Download 1 selected episode?")
    #expect(Policy.isDestructive(.removeDownload))
    #expect(Policy.isDestructive(.markAsUnplayed) == false)
  }

  @Test("Select All says it covers only the loaded rows while more can load")
  func selectAllTitle() {
    #expect(Policy.selectAllTitle(isEverythingSelected: false, hasMore: true) == "Select All Loaded")
    #expect(Policy.selectAllTitle(isEverythingSelected: false, hasMore: false) == "Select All")
    #expect(Policy.selectAllTitle(isEverythingSelected: true, hasMore: true) == "Deselect All")
  }

  // MARK: - Download All

  @Test("Download All asks at ten or more and names the cap when it applies")
  func downloadAllConfirmation() {
    #expect(Policy.downloadAllRequiresConfirmation(count: 9) == false)
    #expect(Policy.downloadAllRequiresConfirmation(count: 10))
    #expect(Policy.downloadAllConfirmationMessage(count: 12, exceedsCap: false) == "Download 12 episodes?")
    #expect(
      Policy.downloadAllConfirmationMessage(count: 100, exceedsCap: true)
        == "Download 100 episodes? Downloads are limited to 100 at a time.")
    #expect(Policy.downloadAllTitle(isSearching: false) == "Download All")
    #expect(Policy.downloadAllTitle(isSearching: true) == "Download All Shown")
  }
}
