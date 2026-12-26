import ABSApi
import AppModel
import DesignSystem
import Persistence
import PlayerCore
import ReaderCore
import SwiftUI
import SyncEngine

extension LibraryShellView {

  /// `nil` when reachability is unknown or fine; the indicator is absent, not dimmed.
  var connectivityStatus: ConnectivityStatusDescription? {
    guard let connectivityModel = dependencies.connectivityModel else { return nil }
    return ConnectivityStatusPolicy.indicator(for: connectivityModel.reachability)
  }

  /// One declaration supplies every root navigation bar, so SwiftUI resizes one Liquid Glass group
  /// across tab transitions. Built from `rootToolbarTrailingOrder`: declarations below follow
  /// `RootToolbarTrailingItem.allCases`, of which each section's order is a subsequence
  /// (`toolbarOrdersAreExpressibleByTheShell` pins it). A `ForEach` doesn't satisfy
  /// `ToolbarContentBuilder` here.
  @ToolbarContentBuilder
  func rootToolbar(
    for section: NavigationModel.Section
  ) -> some ToolbarContent {
    statusToolbar(for: section)
    sectionToolbar(for: section)
  }

  @ToolbarContentBuilder
  private func statusToolbar(for section: NavigationModel.Section) -> some ToolbarContent {
    // Leading, and unconditional across sections: reachability is one shell-wide fact, so a
    // per-section answer would let three tabs imply by silence that the server is fine. Not part
    // of `rootToolbarTrailingOrder`, which only arbitrates per-section trailing controls.
    let showsShellStatus = LibraryShellPresentation.showsShellStatus(in: section)
    if showsShellStatus, let status = connectivityStatus {
      ToolbarItem(placement: .topBarLeading) {
        // Grey, not the sign-in indicator's orange: being offline is a state the user chose or
        // can see, and the dimmed cards already say what it costs.
        ShellStatusIndicatorView(
          title: status.title,
          message: status.message,
          systemImage: status.systemImage,
          tint: WhirrColorToken.textSecondary.color,
          actionTitle: status.retryTitle,
          onAction: dependencies.requestReachabilityProbe)
      }
    }

    // Leading and unconditional: whether this device's stored sign-in still works is one
    // shell-wide fact. It follows connectivity because while the server is unreachable,
    // reconnecting cannot succeed. Never a banner: it must not cover the Settings button beside
    // it, the only route to signing out of an account the server no longer recognises.
    if showsShellStatus, let authRecoveryPresentation,
      authRecoveryPresentation.isIndicatorVisible
    {
      ToolbarItem(placement: .topBarLeading) {
        ShellStatusIndicatorView(
          title: AuthRecoveryCopy.indicatorTitle,
          message: AuthRecoveryCopy.indicatorMessage,
          systemImage: AuthRecoveryCopy.indicatorSystemImage,
          actionTitle: AuthRecoveryCopy.reconnectActionLabel,
          actionAccessibilityHint: AuthRecoveryCopy.reconnectActionAccessibilityHint,
          onAction: { authRecoveryPresentation.presentSheet() }
        )
        .accessibilityIdentifier(AuthRecoveryAccessibilityID.indicator)
      }
    }

    // Leading with the other shell-wide facts, and only while a book or episode is queued or downloading.
    // Reads the presence alone, so progress ticks redraw the indicator, never this toolbar.
    if showsShellStatus, showsDownloadActivity {
      ToolbarItem(placement: .topBarLeading) {
        DownloadActivityIndicator(model: downloadActivity) {
          navigation.navigate(to: .storage)
        }
      }
    }
  }

  @ToolbarContentBuilder
  private func sectionToolbar(for section: NavigationModel.Section) -> some ToolbarContent {
    let order = LibraryShellPresentation.rootToolbarTrailingOrder(
      in: section,
      tabSet: navigation.tabSet,
      nativeSubscriptionsEnabled: root.nativeSubscriptionsEnabled,
      isSelecting: selectionChrome.isSelecting)

    // `showsSelectionEntry` decides presence, not enablement: Authors and Series have no selection
    // at all, so the control is absent there rather than permanently dim. An empty Titles list
    // keeps it and dims it, as the other three screens do. Presence comes from the browse mode
    // this shell owns, not from a flag the browse root writes on appearance.
    if order.contains(.select),
      LibraryShellPresentation.showsSelectionEntry(in: libraryBrowseMode)
    {
      ToolbarItem(placement: .topBarTrailing) {
        SelectionEntryButton(
          screen: .libraryTitles, isEnabled: librarySelectionEntry.hasSelectableRows
        ) {
          librarySelectionEntry.editMode = .active
        }
      }
    }

    if order.contains(.filter) {
      ToolbarItem(placement: .topBarTrailing) {
        // Both tabs mount the same funnel over their own model.
        if section == .search, let searchModel = content.searchModel {
          BrowseFilterMenu(model: searchModel, usesFilterSheet: contentTypeSize.isAccessibilitySize)
            .dynamicTypeSize(contentTypeSize)
        } else if let browseModel = content.browseModel {
          BrowseFilterMenu(
            model: browseModel, appliesCategoriesOnly: libraryBrowseMode == .collections,
            usesFilterSheet: contentTypeSize.isAccessibilitySize
          )
          .dynamicTypeSize(contentTypeSize)
        }
      }
    }

    if order.contains(.addFeed) {
      ToolbarItem(placement: .topBarTrailing) {
        Button(PodcastsViewPresentation.addPodcastActionLabel, systemImage: "plus") {
          presentAddFeedSheet()
        }
      }
    }

    if order.contains(.arrange) {
      NativePodcastShowsToolbar.items(
        model: nativePodcastShowsModel,
        session: $nativePodcastShowsEditingSession,
        isEditingAllowed: NativePodcastShowsViewPresentation.isEditingAllowed(
          for: nativePodcastShowsModel.state),
        reduceMotion: reduceMotion,
        layout: showGridDensityStore,
        episodeBadges: episodeBadgePreference)
    }

    if order.contains(.layout) {
      ToolbarItem(placement: .topBarTrailing) {
        PodcastShowsLayoutMenu(
          layout: connectedShowGridDensityStore, episodeBadges: episodeBadgePreference,
          contentTypeSize: contentTypeSize)
      }
    }

    if order.contains(.settings) {
      ToolbarItem(placement: .topBarTrailing) {
        Button {
          navigation.presentSettings()
        } label: {
          Label(
            "Settings",
            systemImage: LibraryShellPresentation.settingsSystemImage
          )
        }
      }
    }
  }
}
