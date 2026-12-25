import AppModel
import Foundation
import Persistence

/// Every row the show's options menu can contain. Admin-only routes (API-CONVENTIONS rule 26) must
/// not appear (`showMenuHasNoAdminActions`). `saveShow` only enters multi-select Save to
/// Audiobookshelf (ADR 0017 item 6), for a followed feed with no server copy.
enum PodcastShowMenuAction: String, Equatable, CaseIterable {
  /// A deep link into the Settings sheet, not server management.
  case openSettings = "open-settings"
  /// Opens selection with one episode pre-selected; nothing is sent until the user saves.
  case saveShow = "save-show-to-audiobookshelf"
  case removeAllDownloads = "remove-all-downloads"
  case unsubscribe = "unsubscribe"
  /// Drawn as a `ShareLink` and offered only with a URL `PodcastShareGate` passed.
  case shareShow = "share-show"
}

nonisolated extension PodcastShowViewPresentation {
  /// One row of the show's options menu. `group` drives the dividers: a change of group is a
  /// separator. Sort and Season are pickers the view draws above these rows, not rows themselves.
  struct ShowMenuItem: Equatable, Identifiable {
    let id: String
    let label: String
    let systemImage: String?
    let hint: String
    let isEnabled: Bool
    let isDestructive: Bool
    let group: Int
    /// A row drawn as a `ShareLink` rather than a button.
    let shareURL: URL?

    init(
      id: String,
      label: String,
      systemImage: String?,
      hint: String,
      isEnabled: Bool,
      isDestructive: Bool = false,
      group: Int,
      shareURL: URL? = nil
    ) {
      self.id = id
      self.label = label
      self.systemImage = systemImage
      self.hint = hint
      self.isEnabled = isEnabled
      self.isDestructive = isDestructive
      self.group = group
      self.shareURL = shareURL
    }
  }

  /// Show actions follow the list pickers, with the destructive action in its own group.
  static func showMenu(
    removableCount: Int,
    isSearchActive: Bool = false,
    isNativeFeed: Bool = false,
    offersSaveShow: Bool = false,
    shareURL: URL? = nil
  ) -> [ShowMenuItem] {
    var items: [ShowMenuItem] = []
    if let shareURL {
      items.append(
        ShowMenuItem(
          id: PodcastShowMenuAction.shareShow.rawValue,
          label: shareShowLabel, systemImage: shareSystemImage,
          hint: "Shares a link to this show's website.", isEnabled: true, group: 1,
          shareURL: shareURL))
    }
    if offersSaveShow {
      items.append(
        ShowMenuItem(
          id: PodcastShowMenuAction.saveShow.rawValue,
          label: NativeEpisodeServerSaveCopy.showSaveAction,
          systemImage: NativeEpisodeServerSaveCopy.saveSystemImage,
          hint: NativeEpisodeServerSaveCopy.showSaveHint,
          isEnabled: true, group: 1))
    }
    items.append(
      ShowMenuItem(
        id: PodcastShowMenuAction.openSettings.rawValue,
        label: "Show Settings",
        systemImage: "gearshape",
        hint: "Opens this show's automatic download settings.",
        isEnabled: true, group: 1))
    items.append(
      destructiveItem(
        isNativeFeed: isNativeFeed, removableCount: removableCount, isSearchActive: isSearchActive))
    return items
  }

  /// Unfollow for a device-owned feed, whose feed address has nowhere to go inside the app
  /// (`nativeShowMenuOffersUnfollowOnly`); otherwise Remove All Downloads.
  private static func destructiveItem(
    isNativeFeed: Bool, removableCount: Int, isSearchActive: Bool
  ) -> ShowMenuItem {
    if isNativeFeed {
      return ShowMenuItem(
        id: PodcastShowMenuAction.unsubscribe.rawValue,
        label: "Unfollow Show", systemImage: "minus.circle",
        hint: "Removes this podcast from this device.", isEnabled: true,
        isDestructive: true, group: 2)
    }
    return ShowMenuItem(
      id: PodcastShowMenuAction.removeAllDownloads.rawValue,
      label: isSearchActive ? "Remove Shown Downloads" : "Remove All Downloads",
      systemImage: "trash",
      hint: "Deletes the downloaded files for the episodes currently shown.",
      isEnabled: removableCount > 0, isDestructive: true, group: 2)
  }

  /// The sort picker's title and glyph. Native shows only; the picker's checkmark marks the order
  /// in effect and its subtitle names it.
  static let sortPickerTitle = "Sort"
  static let sortSystemImage = "arrow.up.arrow.down"

  static func sortLabel(_ order: RSSEpisodeSortOrder) -> String {
    switch order {
    case .newestFirst: "Newest First"
    case .oldestFirst: "Oldest First"
    }
  }

  /// Deleting files off the device is destructive and nothing here undoes it, so it always asks,
  /// unlike mark-all, which only asks past a bulk threshold. The copy follows `StorageCopy`:
  /// name what goes, and say it can come back.
  static func removeAllConfirmation(count: Int) -> String? {
    guard count > 0 else { return nil }
    return count == 1
      ? "This deletes 1 downloaded episode from this device. You can download them again later."
      : "This deletes \(count) downloaded episodes from this device. You can download them again later."
  }

  /// Presented as an alert, not a confirmation dialog: a dialog raised from a toolbar menu is
  /// anchored to that menu on regular-width, giving a popover bubble beside the menu with no
  /// Cancel. An alert is centred and keeps both buttons on every size class: a short title, the
  /// consequence in the message.
  static let unsubscribeConfirmationTitle = "Unfollow this podcast?"
  static let unsubscribeConfirmationMessage =
    "Its downloads, archived episodes and listening history will be deleted from this device."
  static let unsubscribeConfirmLabel = "Unfollow"

  /// Above this many rows a mark-all is worth a question: nothing on this screen undoes it in one
  /// gesture. Below it the confirmation is just friction.
  static let markAllConfirmationThreshold = 20

  static func markAllConfirmation(count: Int, isFinished: Bool) -> String? {
    guard count > markAllConfirmationThreshold else { return nil }
    return isFinished
      ? "Mark \(count) episodes as played?"
      : "Return \(count) episodes to the beginning?"
  }

  /// Where the overflow's "Show Settings" row goes: `[.podcastSettings,
  /// .podcastShowSettings(itemID:)]` on the `.settings` stack, one push deep so Back lands on
  /// Podcast Settings. `NavigationModel.navigate(to:)` raises this as the presented sheet rather
  /// than switching the visible section, so Done returns to the show the menu was opened from.
  static func showSettingsDestination(
    itemID: String, titleSeed: String? = nil
  ) -> NavigationModel.Destination {
    NavigationModel.Destination(
      section: .settings,
      path: [.podcastSettings, .podcastShowSettings(itemID: itemID, titleSeed: titleSeed)])
  }
}
