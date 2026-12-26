import AppModel
import Persistence
import SwiftUI

extension PodcastShowView {
  /// The trailing control is one options menu rather than a row of buttons. Viewing the queue
  /// belongs to the player alone, so this screen does not observe it. Server diagnostics live in
  /// Show Settings, not on this page. The pickers that shape the list lead, then the action rows.
  var optionsMenu: some View {
    Menu {
      if let source = PodcastShowSourcePresentation.showCaption(itemID: itemID) {
        Label(source, systemImage: PodcastShowViewPresentation.sourceCaptionSymbolName(for: itemID))
      }
      listShapePickers
      let items = optionsMenuItems
      ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
        if index > 0, items[index - 1].group != item.group {
          Divider()
        }
        optionsMenuRow(item)
      }
    } label: {
      Label("Podcast Options", systemImage: "ellipsis")
    }
    .accessibilityIdentifier(PodcastAccessibilityID.showOptions)
  }

  var optionsMenuItems: [PodcastShowViewPresentation.ShowMenuItem] {
    PodcastShowViewPresentation.showMenu(
      removableCount: model.isNativeFeed ? 0 : model.showMenuCounts.removable,
      isSearchActive: LibraryQuickFilter.isEffective(model.episodeQuery),
      isNativeFeed: model.isNativeFeed,
      offersSaveShow: model.serverSave.offersSaveShow,
      shareURL: PodcastShareGate.shareableURL(
        model.websiteURL,
        credentialReadCleared: model.serverSave.isCredentialReadCompleteWithNoCredential))
  }

  @ViewBuilder
  func optionsMenuRow(_ item: PodcastShowViewPresentation.ShowMenuItem) -> some View {
    if let shareURL = item.shareURL {
      ShareLink(item: shareURL) {
        Label(
          item.label,
          systemImage: item.systemImage ?? PodcastShowViewPresentation.shareSystemImage)
      }
      .accessibilityHint(item.hint)
    } else {
      Button(role: item.isDestructive ? .destructive : nil) {
        perform(showMenuItem: item)
      } label: {
        if let systemImage = item.systemImage {
          Label(item.label, systemImage: systemImage)
        } else {
          Text(item.label)
        }
      }
      .disabled(item.isEnabled == false)
      .accessibilityHint(item.hint)
    }
  }

  /// Sort (native shows) and Season (two or more seasons), each a submenu whose subtitle carries
  /// the choice in effect, so a narrowed or reordered list is explained one tap away.
  @ViewBuilder
  var listShapePickers: some View {
    let sortOrder = columnWidth == nil || loadedItem == nil ? model.sortOrder : nil
    let hasSeasons = model.availableSeasons.isEmpty == false
    if let sortOrder {
      sortPicker(selected: sortOrder)
    }
    if hasSeasons {
      seasonPicker
    }
    if sortOrder != nil || hasSeasons {
      Divider()
    }
  }

  func sortPicker(selected: RSSEpisodeSortOrder) -> some View {
    Picker(
      selection: Binding(
        get: { selected },
        set: { order in Task { await model.setSortOrder(order) } })
    ) {
      ForEach(RSSEpisodeSortOrder.allCases, id: \.self) { order in
        Text(PodcastShowViewPresentation.sortLabel(order)).tag(order)
      }
    } label: {
      Label(
        PodcastShowViewPresentation.sortPickerTitle,
        systemImage: PodcastShowViewPresentation.sortSystemImage)
    }
    .pickerStyle(.menu)
  }

  var seasonPicker: some View {
    Picker(
      selection: Binding(get: { model.selectedSeason }, set: { model.selectSeason($0) })
    ) {
      Text(PodcastShowViewPresentation.allSeasonsLabel).tag(String?.none)
      ForEach(model.availableSeasons, id: \.self) { season in
        Text(PodcastShowViewPresentation.seasonLabel(season)).tag(String?.some(season))
      }
    } label: {
      Label(PodcastShowViewPresentation.seasonPickerTitle, systemImage: "number")
    }
    .pickerStyle(.menu)
    .accessibilityIdentifier(PodcastAccessibilityID.seasonPicker)
  }
}
