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
  /// both Arrange menus open with these. A screen with no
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

/// The connected Podcasts root's Layout sheet. Its icon is the current layout, so the bar says how
/// Your Shows is drawn. The pushed Your Shows page offers the same two controls in its Arrange
/// menu, over the same store.
struct PodcastShowsLayoutMenu: View {
  let layout: PodcastShowGridDensityStore
  let episodeBadges: PodcastEpisodeBadgePreference?

  // The toolbar environment caps Dynamic Type. Use the page's size for presentation.
  let contentTypeSize: DynamicTypeSize
  @State private var presentsLayout = false

  var body: some View {
    Button {
      presentsLayout = true
    } label: {
      Label(PodcastShowsViewPresentation.layoutMenuLabel, systemImage: layout.density.systemImage)
    }
    .sheet(isPresented: $presentsLayout) {
      NavigationStack {
        Form {
          Picker(
            PodcastShowsViewPresentation.layoutMenuLabel,
            selection: Binding(get: { layout.density }, set: { layout.set($0) })
          ) {
            ForEach(PodcastShowGridDensity.allCases, id: \.self) { option in
              Group {
                if contentTypeSize.isAccessibilitySize {
                  Text(option.label)
                } else {
                  Label(option.label, systemImage: option.systemImage)
                    .labelStyle(.titleAndIcon)
                }
              }
              .tag(option)
            }
          }
          .pickerStyle(.inline)
          .labelsHidden()

          if let episodeBadges, layout.offersEpisodeBadges {
            Section {
              Toggle(
                PodcastEpisodeBadgePreference.menuTitle,
                isOn: Binding(get: { episodeBadges.isEnabled }, set: { episodeBadges.setEnabled($0) })
              )
              .tint(AppChrome.brandTint)
              .accessibilityHint(PodcastEpisodeBadgePreference.menuSubtitle)
            } footer: {
              Text(PodcastEpisodeBadgePreference.menuSubtitle)
                .foregroundStyle(AppChrome.promptInk)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
        }
        .navigationTitle(PodcastShowsViewPresentation.layoutMenuLabel)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") { presentsLayout = false }
          }
        }
      }
      .dynamicTypeSize(contentTypeSize)
      // Keep the small footer legible over bright or saturated show covers.
      .presentationBackground(Color(uiColor: .systemGroupedBackground))
      .adaptiveSheetPresentation(
        role: .form, compactDetents: contentTypeSize >= .xxLarge ? [.large] : [.medium, .large])
    }
  }
}
