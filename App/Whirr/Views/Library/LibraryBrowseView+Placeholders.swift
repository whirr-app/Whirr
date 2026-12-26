import AppModel
import DesignSystem
import Persistence
import SwiftUI

/// The loading, empty and error states of the four modes. Both layouts draw them as content below
/// the chips. `filteredEmpty` and `queryEmpty` are not here: the mode's rows draw them.
extension LibraryBrowseRootView {
  /// The state of the mode on screen, or `nil` when its rows have something to draw.
  var modePlaceholder: LibraryBrowsePresentation.Placeholder? {
    switch mode {
    case .titles:
      LibraryBrowsePresentation.placeholder(for: browseModel.state, filters: browseModel.filters)
    case .authors:
      authorsModel.flatMap { Self.entityPlaceholder(for: $0.state, kind: $0.kind) }
    case .series:
      seriesModel.flatMap { Self.entityPlaceholder(for: $0.state, kind: $0.kind) }
    case .collections:
      collectionsModel.flatMap { LibraryCollectionsPresentation.placeholder(for: $0.state) }
    }
  }

  static func entityPlaceholder(
    for state: AuthorSeriesBrowseModel.State, kind: SearchResultKind
  ) -> LibraryBrowsePresentation.Placeholder? {
    switch state {
    case .loading:
      .loading(message: "Loading \(AuthorSeriesBrowseCopy.entityNoun(for: kind))…")
    case .empty:
      .empty(
        title: kind == .author ? "No Authors Yet" : "No Series Yet",
        message: kind == .author
          ? "Authors from your default library will appear here."
          : "Series from your default library will appear here.",
        systemImage: kind == .author ? "person.2" : "books.vertical")
    case .error:
      .error(
        title: "Couldn't Load \(kind == .author ? "Authors" : "Series")",
        message: "Pull to refresh or try again.",
        systemImage: "exclamationmark.triangle",
        action: .retry)
    case .loaded, .filteredEmpty:
      nil
    }
  }

  func retryModePlaceholder() {
    Task {
      switch mode {
      case .titles: await browseModel.refresh()
      case .authors: await authorsModel?.refresh()
      case .series: await seriesModel?.refresh()
      // Collections has no error state.
      case .collections: break
      }
    }
  }
}

/// One placeholder as a row of the list or a cell of the grid.
struct LibraryBrowsePlaceholderView: View {
  let placeholder: LibraryBrowsePresentation.Placeholder
  let onRetry: () -> Void

  var body: some View {
    content
      .frame(maxWidth: .infinity)
      .allowsHitTesting(placeholder.allowsHitTesting)
  }

  @ViewBuilder
  private var content: some View {
    switch placeholder {
    case .loading(let message):
      LoadingStateView(message: message)
    case .empty(let title, let message, let systemImage):
      EmptyStateView(title: title, message: message, systemImage: systemImage)
    case .error(let title, let message, let systemImage, let action):
      ErrorStateView(
        title: title, message: message, systemImage: systemImage, retryTitle: action.label,
        retryAction: onRetry
      )
      // Keeps the button the only tap target; a list otherwise gives it the whole row.
      .buttonStyle(.borderless)
    }
  }
}
