import AppModel
import SwiftUI

/// Whether the "search for this author, narrator or creator" actions are offered: whenever the tab
/// set draws a Search tab to open. The podcasts-only Search searches the followed shows and their
/// episodes locally, so a name the listener tapped is never sent to the directory by these actions;
/// the directory is asked only on the search field's submit.
///
/// An environment value rather than passing `nil` closures: a nil closure would still draw the row
/// and do nothing, and the menus that draw it are several screens away from the shell.
enum GlobalSearchActionsPresentation {
  static func isAvailable(tabSet: NavigationModel.TabSet) -> Bool {
    tabSet.sections.contains(.search)
  }
}

/// Defaults on, so previews, the UI harness and any surface composed outside a shell keep their
/// existing menus.
private struct GlobalSearchActionsAvailableKey: EnvironmentKey {
  static let defaultValue = true
}

extension EnvironmentValues {
  var globalSearchActionsAvailable: Bool {
    get { self[GlobalSearchActionsAvailableKey.self] }
    set { self[GlobalSearchActionsAvailableKey.self] = newValue }
  }
}
