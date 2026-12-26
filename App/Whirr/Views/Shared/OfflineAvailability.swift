import AppModel
import Persistence
import SwiftUI
import SyncEngine

/// What a browse card needs to know to dim a title that can't play offline. Present in the
/// environment only while the device has no network path; `nil` otherwise, so while online no card
/// reads download presence for this.
///
/// Carries the shell's store rather than a snapshot: a card's read of `audioPresence` subscribes
/// that card alone, so a download finishing undims its card without redrawing the rest.
struct OfflineAvailability: Equatable {
  let reason: ServerUnreachableReason
  let downloadStatus: DownloadStatusStore

  /// The environment value for this reachability. Only a confirmed absence of network counts; a
  /// believed server outage stays latched long after it clears and dims nothing.
  static func make(
    reachability: ServerReachability?, downloadStatus: DownloadStatusStore
  ) -> OfflineAvailability? {
    guard case .unreachable(.noNetworkPath, _) = reachability else { return nil }
    return OfflineAvailability(reason: .noNetworkPath, downloadStatus: downloadStatus)
  }

  func isUnplayable(itemID: String, episodeID: String?) -> Bool {
    OfflinePlayability.isUnplayable(
      reachability: .unreachable(reason, since: .distantPast),
      audioPresence: downloadStatus.audioPresence(for: itemID, episodeID: episodeID),
      hasResolvedPresence: downloadStatus.hasResolvedAudioPresence)
  }

  /// An ebook opens in the reader, which reads only a downloaded file, so it turns on the ebook's
  /// own download. An ebook item has no audio rows, so its combined presence is the ebook's.
  func isUnreadable(itemID: String) -> Bool {
    OfflinePlayability.isUnplayable(
      reachability: .unreachable(reason, since: .distantPast),
      audioPresence: downloadStatus.presence(for: itemID),
      hasResolvedPresence: downloadStatus.hasResolvedPresence)
  }

  /// Ignores the outage's `since:`, so a re-confirmed outage redraws no card.
  static func == (lhs: OfflineAvailability, rhs: OfflineAvailability) -> Bool {
    lhs.reason == rhs.reason && lhs.downloadStatus === rhs.downloadStatus
  }
}

/// The title a card stands for, as the offline rule needs it. `category` sends an ebook to its own
/// download rather than audio; leave it nil where the card can't be one.
nonisolated struct OfflineTitle: Equatable, Sendable {
  let itemID: String
  var episodeID: String? = nil
  var category: ItemMediaCategory? = nil
}

extension EnvironmentValues {
  @Entry var offlineAvailability: OfflineAvailability? = nil
}

extension Optional where Wrapped == OfflineAvailability {
  /// Whether a card for this title dims. False while online and for an empty item id. An ebook's
  /// card opens the reader, not the player, so it dims by its ebook download, not missing audio;
  /// pass `category` where the card knows it.
  func isUnplayable(
    itemID: String, episodeID: String?, category: ItemMediaCategory? = nil
  ) -> Bool {
    guard let self, itemID.isEmpty == false else { return false }
    if category == .ebook { return self.isUnreadable(itemID: itemID) }
    return self.isUnplayable(itemID: itemID, episodeID: episodeID)
  }

  func isUnplayable(_ title: OfflineTitle?) -> Bool {
    guard let title else { return false }
    return isUnplayable(itemID: title.itemID, episodeID: title.episodeID, category: title.category)
  }
}

extension OfflineAvailability {
  /// A row whose label is a plain string (`WideCompactCard`) appends the copy to it instead of
  /// through `unavailableOfflineAccessibility`, which would land on its container.
  static func spokenLabel(_ label: String, isUnplayable: Bool) -> String {
    guard isUnplayable else { return label }
    return label.isEmpty
      ? ItemDownloadCopy.unavailableOffline : "\(label), \(ItemDownloadCopy.unavailableOffline)"
  }
}

extension View {
  /// Appends "unavailable offline" to this element's own label, so it reads with the dimmed cover.
  /// Always applied, never conditionally, so going offline doesn't change the card's identity.
  func unavailableOfflineAccessibility(_ isUnplayable: Bool) -> some View {
    accessibilityLabel { label in
      label
      if isUnplayable { Text(ItemDownloadCopy.unavailableOffline) }
    }
  }
}

/// Sets `offlineAvailability` for everything below it. Reachability is read in this modifier's own
/// body, so an outage invalidates this host and the cards that read the value, not the shell.
struct OfflineAvailabilityHost: ViewModifier {
  let connectivityModel: ConnectivityModel?
  let downloadStatus: DownloadStatusStore

  func body(content: Content) -> some View {
    content.environment(
      \.offlineAvailability,
      OfflineAvailability.make(
        reachability: connectivityModel?.reachability, downloadStatus: downloadStatus))
  }
}
