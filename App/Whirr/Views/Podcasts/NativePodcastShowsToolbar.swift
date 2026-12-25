import AppModel
import DesignSystem
import Persistence
import SwiftUI

/// The followed shows' Arrange menu (layout; Sort By and Edit Order; Hide Caught Up), declared once.
/// While reordering it gives way to Done. The pushed all-shows page owns its toolbar; the
/// podcasts-only Shows tab root does not, because a root's toolbar belongs to the shell (see
/// `RootToolbarTrailingItem`). Both hosts pass one `PodcastShowsEditingSession`, so the control
/// and the grid's drag order always agree.
///
/// There is no reset: choosing Alphabetical sorts alphabetically and keeps the custom order for
/// a later return to Custom.
enum NativePodcastShowsToolbar {
  @ToolbarContentBuilder
  static func items(
    model: NativePodcastShowsModel,
    session: Binding<PodcastShowsEditingSession>,
    isEditingAllowed: Bool,
    reduceMotion: Bool,
    layout: PodcastShowGridDensityStore? = nil,
    episodeBadges: PodcastEpisodeBadgePreference? = nil
  ) -> some ToolbarContent {
    if PodcastShowsViewPresentation.arrangeMenuIsAvailable(isEditing: session.wrappedValue.isEditing) {
      ToolbarItem(placement: .topBarTrailing) {
        arrangeMenu(
          model: model, isEditingAllowed: isEditingAllowed, layout: layout,
          episodeBadges: episodeBadges,
          onReorder: {
            setEditing(true, session: session, order: model.shows.map(\.serverItemId), reduceMotion: reduceMotion)
          })
      }
    } else {
      ToolbarItem(placement: .topBarTrailing) {
        Button(PodcastShowsViewPresentation.doneButtonTitle) {
          setEditing(false, session: session, order: [], reduceMotion: reduceMotion)
        }
      }
    }
  }

  private static func setEditing(
    _ editing: Bool, session: Binding<PodcastShowsEditingSession>, order: [String],
    reduceMotion: Bool
  ) {
    withAnimation(PodcastShowsViewPresentation.editModeAnimation(reduceMotion: reduceMotion)) {
      if editing {
        session.wrappedValue.beginEditing(order: order)
      } else {
        session.wrappedValue.endEditing()
      }
    }
  }

  private static func arrangeMenu(
    model: NativePodcastShowsModel,
    isEditingAllowed: Bool,
    layout: PodcastShowGridDensityStore?,
    episodeBadges: PodcastEpisodeBadgePreference?,
    onReorder: @escaping () -> Void
  ) -> some View {
    Menu {
      PodcastShowsArrangeMenuItems.layoutSections(layout, episodeBadges: episodeBadges)
      Section {
        PodcastShowsArrangeMenuItems.sortByPicker(
          selection: Binding(
            get: { model.sortMode },
            set: { mode in Task { await model.setSortMode(mode) } }),
          modes: NativePodcastShowsViewPresentation.sortModeMenuOrder,
          label: NativePodcastShowsViewPresentation.sortModeLabel)
        if PodcastShowsViewPresentation.reorderIsOffered(isEditingAllowed: isEditingAllowed) {
          PodcastShowsArrangeMenuItems.editOrderButton(action: onReorder)
        }
      }
      if let layout, layout.scope.offersHideCaughtUp {
        Section {
          Toggle(
            "Hide Caught Up",
            isOn: Binding(get: { layout.hideCaughtUp }, set: { layout.setHideCaughtUp($0) })
          )
          .tint(AppChrome.brandTint)
        }
      }
    } label: {
      PodcastShowsArrangeMenuItems.label
    }
  }
}
