import AppModel
import DesignSystem
import SwiftUI

/// Which sections the Podcasts tab's All layout shows, and in what order, driving the preferences
/// `PodcastsView` reads. Both read and write through `PodcastsSectionPreferencesStore`, so they
/// resolve defaults by the same rule (`PodcastsRootSectionPreferences`). The same
/// always-editing checklist as `HomeSettingsView`; see it for why the checkmark is drawn, and why
/// every row also has Move Up / Move Down (WCAG SC 2.5.7).
struct PodcastsSettingsView: View {
  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif
  private let store: PodcastsSectionPreferencesStore

  /// The scope picks both the storage keys and the cases listed, so the connected app's list never
  /// gains Up Next or Saved for Later.
  init(
    scope: PodcastsRootSectionScope = .connected,
    store: PodcastsSectionPreferencesStore? = nil
  ) {
    self.store = store ?? PodcastsSectionPreferencesStore.shared(for: scope)
  }

  private var preferences: PodcastsRootSectionPreferences { store.preferences }

  @Environment(\.dynamicTypeSize) private var typeSize
  var body: some View {
    #if DEBUG
      let _ = renderProbe?.count("PodcastsSettingsView")
    #endif
    List {
      Section {
        ForEach(preferences.order, id: \.self) { section in
          row(for: section)
            .accessibilityIdentifier(
              PodcastsViewPresentation.sectionRowAccessibilityIDPrefix + section.rawValue
            )
            .contextMenu { reorderItems(for: section) }
            .accessibilityAction(named: Text(SettingsCopy.moveSectionUp)) { step(section, by: -1) }
            .accessibilityAction(named: Text(SettingsCopy.moveSectionDown)) { step(section, by: 1) }
        }
        .onMove(perform: move)
      } header: {
        Text(SettingsCopy.homeSectionsHeader).foregroundStyle(AppChrome.promptInk)
      }
    }
    .listStyle(.insetGrouped)
    .environment(\.editMode, .constant(.active))
    .scrollContentBackground(.hidden)
    .background(WhirrColorToken.groupedSurface.color.ignoresSafeArea())
    .navigationTitle(PodcastsViewPresentation.sectionsSettingsTitle)
  }

  private func row(for section: PodcastsRootSection) -> some View {
    let isVisible = preferences.isVisible(section)
    return Button {
      store.save(preferences.setting(section, isVisible: isVisible == false))
    } label: {
      let layout =
        typeSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: WhirrSpacing.xxSmall))
        : AnyLayout(HStackLayout(spacing: WhirrSpacing.small))
      layout {
        // No label: the row's `isSelected` trait says it. Palette rendering as `HomeSettingsView`.
        Image(systemName: isVisible ? "checkmark.circle.fill" : "circle")
          .symbolRenderingMode(.palette)
          .foregroundStyle(
            isVisible ? AppChrome.onTint : WhirrColorToken.textSecondary.color,
            AppChrome.brandTint
          )
          .imageScale(.large)
          .dynamicTypeSize(...DynamicTypeSize.xLarge)
          .accessibilityHidden(true)
        Text(PodcastsViewPresentation.rootSectionTitle(section))
          .foregroundStyle(WhirrColorToken.textPrimary.color)
        if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isVisible ? .isSelected : [])
  }

  @ViewBuilder
  private func reorderItems(for section: PodcastsRootSection) -> some View {
    Button(SettingsCopy.moveSectionUp, systemImage: "arrow.up") { step(section, by: -1) }
      .disabled(preferences.canStep(section, by: -1) == false)
    Button(SettingsCopy.moveSectionDown, systemImage: "arrow.down") { step(section, by: 1) }
      .disabled(preferences.canStep(section, by: 1) == false)
  }

  private func step(_ section: PodcastsRootSection, by offset: Int) {
    store.save(preferences.stepping(section, by: offset))
  }

  private func move(fromOffsets: IndexSet, toOffset: Int) {
    store.save(preferences.moving(fromOffsets: fromOffsets, toOffset: toOffset))
  }
}

extension SettingsMode {
  /// Settings › Podcasts › Podcast Sections edits the arrangement of the root this mode draws.
  var rootSectionScope: PodcastsRootSectionScope {
    switch self {
    case .connected: .connected
    case .podcastsOnly: .podcastsOnly
    }
  }
}
