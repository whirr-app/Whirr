import SwiftUI

/// The rows both shows screens' Arrange menus share, so the followed and server menus read the
/// same: Layout as one row of icons, then Sort By beside Edit Order (D4 in the podcast UI
/// consolidation plan).
enum PodcastShowsArrangeMenuItems {
  static var label: some View {
    Label(
      PodcastShowsViewPresentation.arrangeMenuLabel,
      systemImage: PodcastShowsViewPresentation.arrangeMenuSystemImage)
  }

  /// A `.palette` row with no section header: the icons say what it does. In a menu the picker's
  /// label, or an accessibility label, becomes that header, and `.labelsHidden()` does not remove
  /// it, so the label is empty. Each icon keeps its name, which VoiceOver reads.
  static func layoutPicker(_ store: PodcastShowGridDensityStore) -> some View {
    Picker(selection: Binding(get: { store.density }, set: { store.set($0) })) {
      ForEach(PodcastShowGridDensity.allCases, id: \.self) { option in
        Label(option.label, systemImage: option.systemImage).tag(option)
      }
    } label: {
      EmptyView()
    }
    .pickerStyle(.palette)
  }

  /// The Layout icons, then the Episode Badges switch wherever the layout draws a recent count:
  /// both Arrange menus and the connected root's Layout menu open with these. A screen with no
  /// layout choice draws Standard tiles, which carry badges.
  @ViewBuilder
  static func layoutSections(
    _ layout: PodcastShowGridDensityStore?, episodeBadges: PodcastEpisodeBadgePreference?
  ) -> some View {
    if let layout {
      Section { layoutPicker(layout) }
    }
    if let episodeBadges, layout?.offersEpisodeBadges ?? true {
      Section { episodeBadgesToggle(episodeBadges) }
    }
  }

  /// A submenu whose row shows the current choice.
  static func sortByPicker<Mode: Hashable>(
    selection: Binding<Mode>, modes: [Mode], label: @escaping (Mode) -> String
  ) -> some View {
    Picker(selection: selection) {
      ForEach(modes, id: \.self) { mode in
        Text(label(mode)).tag(mode)
      }
    } label: {
      Label(PodcastShowsViewPresentation.sortByMenuLabel, systemImage: "arrow.up.arrow.down")
    }
    .pickerStyle(.menu)
  }

  /// Separate from the layout icons, which are mutually exclusive; the subtitle says what the
  /// number on a cover counts.
  static func episodeBadgesToggle(_ preference: PodcastEpisodeBadgePreference) -> some View {
    Toggle(
      isOn: Binding(get: { preference.isEnabled }, set: { preference.setEnabled($0) })
    ) {
      Text(PodcastEpisodeBadgePreference.menuTitle)
      Text(PodcastEpisodeBadgePreference.menuSubtitle)
    }
    .tint(AppChrome.brandTint)
  }

  static func editOrderButton(action: @escaping () -> Void) -> some View {
    Button(
      PodcastShowsViewPresentation.reorderActionLabel,
      systemImage: PodcastShowsViewPresentation.reorderSystemImage, action: action)
  }
}

/// The connected Podcasts root's Layout menu. Its icon is the current layout, so the bar says how
/// Your Shows is drawn. The pushed Your Shows page offers the same two controls in its Arrange
/// menu, over the same store.
struct PodcastShowsLayoutMenu: View {
  let layout: PodcastShowGridDensityStore
  let episodeBadges: PodcastEpisodeBadgePreference?

  var body: some View {
    Menu {
      PodcastShowsArrangeMenuItems.layoutSections(layout, episodeBadges: episodeBadges)
    } label: {
      Label(PodcastShowsViewPresentation.layoutMenuLabel, systemImage: layout.density.systemImage)
    }
  }
}
