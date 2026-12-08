import AppModel
import Persistence

/// What a smart list's selection can do to its episodes. Every action but Hide is an
/// `ItemActionsModel` batch; Hide is the list's own.
nonisolated enum SmartListSelectionAction: Hashable, CaseIterable {
  case download, removeDownload, markAsPlayed, markAsUnplayed, addToUpNext, saveForLater, hide

  /// The app's one vocabulary: played is "Finished", unplayed is "Reset Progress".
  var label: MediaActionLabel {
    switch self {
    case .download: MediaActionCopy.download
    case .removeDownload: MediaActionCopy.removeDownloads
    case .markAsPlayed: MediaActionCopy.markAsFinished
    case .markAsUnplayed: MediaActionCopy.resetProgress
    case .addToUpNext: MediaActionCopy.addToUpNext
    case .saveForLater: MediaActionCopy.saveForLater
    case .hide: MediaActionLabel(title: SmartListRowCopy.hide, systemImage: "eye.slash")
    }
  }

  var title: String { label.title }

  /// Nil for Hide, which the list runs itself.
  var batchAction: ItemBatchAction? {
    switch self {
    case .download: .download
    case .removeDownload: .removeDownload
    case .markAsPlayed: .markAsFinished
    case .markAsUnplayed: .resetProgress
    case .addToUpNext: .addToUpNext
    case .saveForLater: .saveForLater
    case .hide: nil
    }
  }
}

/// Eligibility, confirmation and copy for a smart list's selection and its Download All.
nonisolated enum SmartListSelectionPolicy {
  /// The Library's count at which Download, Mark as Finished and Add to Up Next ask first.
  static let largeBatchThreshold = 10

  /// What eligibility reads about one row, resolved by the screen.
  struct Subject: Equatable {
    let status: SmartListEpisodeStatus
    let isSaved: Bool
    let presence: ItemDownloadPresence
    let offersAddToUpNext: Bool
  }

  static func accepts(
    _ action: SmartListSelectionAction, _ subject: Subject, isPresenceResolved: Bool
  ) -> Bool {
    switch action {
    // Before presence resolves, a queued automatic download reads as absent, and a hand request
    // would promote it.
    case .download: isPresenceResolved && subject.presence == .none
    case .removeDownload: subject.presence != .none && subject.presence != .deleting
    case .markAsPlayed: subject.status != .played
    case .markAsUnplayed: subject.status != .unplayed
    case .addToUpNext: subject.offersAddToUpNext
    case .saveForLater: subject.isSaved == false
    case .hide: true
    }
  }

  /// Mark as Finished while any selected episode is unfinished, Reset Progress once all are
  /// finished, so the toolbar offers one of the pair.
  static func progressAction(for selected: [SmartListEpisodeStatus]) -> SmartListSelectionAction {
    selected.isEmpty || selected.contains { $0 != .played } ? .markAsPlayed : .markAsUnplayed
  }

  /// The Library's rule: removing downloads and resetting progress always ask; downloading,
  /// finishing and queueing ask at ten or more; saving and hiding (which has its undo) never do.
  static func requiresConfirmation(_ action: SmartListSelectionAction, count: Int) -> Bool {
    switch action {
    case .removeDownload, .markAsUnplayed: true
    case .download, .markAsPlayed, .addToUpNext: count >= largeBatchThreshold
    case .saveForLater, .hide: false
    }
  }

  static func confirmationMessage(_ action: SmartListSelectionAction, count: Int) -> String {
    let episodes = count == 1 ? "1 selected episode" : "\(count) selected episodes"
    switch action {
    case .download: return "Download \(episodes)?"
    case .removeDownload: return "Remove downloads for \(episodes) from this device?"
    case .markAsPlayed: return "Mark \(episodes) as finished?"
    case .markAsUnplayed: return "Reset progress for \(episodes) to the beginning?"
    case .addToUpNext: return "Add \(episodes) to Up Next?"
    case .saveForLater: return "Save \(episodes) for later?"
    case .hide: return "Hide \(episodes) from this list?"
    }
  }

  static func isDestructive(_ action: SmartListSelectionAction) -> Bool {
    action == .removeDownload
  }

  static func selectAllTitle(isEverythingSelected: Bool, hasMore: Bool) -> String {
    if isEverythingSelected { return SelectionChromePresentation.selectAllTitle(isEverythingSelected: true) }
    return hasMore ? "Select All Loaded" : SelectionChromePresentation.selectAllTitle(isEverythingSelected: false)
  }

  // MARK: - Download All

  static func downloadAllTitle(isSearching: Bool) -> String {
    isSearching ? "Download All Shown" : "Download All"
  }

  /// Ten or more ask first, the Library's threshold for Download.
  static func downloadAllRequiresConfirmation(count: Int) -> Bool {
    count >= largeBatchThreshold
  }

  static let downloadAllConfirmationTitle = "Download Episodes?"

  static func downloadAllConfirmationMessage(count: Int, exceedsCap: Bool) -> String {
    let base = count == 1 ? "Download 1 episode?" : "Download \(count) episodes?"
    guard exceedsCap else { return base }
    return "\(base) Downloads are limited to \(SmartListModel.downloadAllCap) at a time."
  }
}
