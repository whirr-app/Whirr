import AppModel
import DesignSystem
import ReaderCore
import SwiftUI

/// What the search panel shows while it has no hits. Pure so each state's layout is pinned.
enum ReaderSearchEmptyState: Equatable {
  case prompt
  case searching
  case noMatches
  case failed

  static func resolve(query: String, isSearching: Bool, failed: Bool) -> Self {
    if failed { return .failed }
    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .prompt }
    return isSearching ? .searching : .noMatches
  }

  /// Nil while searching, which draws a spinner instead of an icon.
  var systemImage: String? {
    switch self {
    case .prompt: "text.magnifyingglass"
    case .searching: nil
    case .noMatches: "magnifyingglass"
    case .failed: "exclamationmark.magnifyingglass"
    }
  }

  var title: String? {
    switch self {
    case .prompt: "Search This Book"
    case .searching: nil
    case .noMatches: "No Results"
    case .failed: "Search Failed"
    }
  }

  var message: String {
    switch self {
    case .prompt: ReaderCopy.searchNothingTyped
    case .searching: ReaderCopy.searchSearching
    case .noMatches: ReaderCopy.searchNoMatches
    case .failed: ReaderCopy.searchFailed
    }
  }
}

@MainActor
struct ReaderSearchPanel: View {
  @State private var model: ReaderSearchModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  let theme: DesignSystem.ReaderTheme
  let onSelect: (String) -> Void

  init(
    renderer: any EPUBRendering,
    toc: [TOCEntry],
    theme: DesignSystem.ReaderTheme,
    onSelect: @escaping (String) -> Void
  ) {
    self.theme = theme
    self.onSelect = onSelect
    _model = State(initialValue: ReaderSearchModel(renderer: renderer, toc: toc))
  }

  var body: some View {
    VStack(spacing: 0) {
      // A search still running once hits are on screen shows beside the field, not as a row that
      // pushes the results and then pulls them back when it ends. Its slot is always reserved, so
      // the field never resizes and a long query never runs under the spinner.
      HStack(spacing: WhirrSpacing.small) {
        TextField(ReaderCopy.searchPrompt, text: $model.query)
          .textFieldStyle(.roundedBorder)
          .submitLabel(.search)
          .accessibilityLabel(ReaderCopy.searchPrompt)

        ProgressView()
          .controlSize(.small)
          .tint(theme.palette.accentColor)
          .opacity(showsFieldProgress ? 1 : 0)
          .accessibilityHidden(showsFieldProgress == false)
          .accessibilityLabel(ReaderCopy.searchSearching)
          .animation(
            ReaderChromeMotion.animation(reduceMotion: reduceMotion), value: showsFieldProgress)
      }
      .padding(.horizontal, WhirrSpacing.medium)
      .padding(.vertical, WhirrSpacing.small)

      ZStack {
        content
      }
      .animation(ReaderChromeMotion.animation(reduceMotion: reduceMotion), value: contentKey)
    }
    .background(theme.palette.backgroundColor.ignoresSafeArea())
  }

  private var showsFieldProgress: Bool {
    model.isSearching && model.hits.isEmpty == false
  }

  private var emptyState: ReaderSearchEmptyState {
    ReaderSearchEmptyState.resolve(
      query: model.query, isSearching: model.isSearching, failed: model.failure != nil)
  }

  /// Crossfades between the empty states and the results, not on every arriving hit.
  private var contentKey: ReaderSearchEmptyState? {
    model.hits.isEmpty ? emptyState : nil
  }

  @ViewBuilder private var content: some View {
    if model.hits.isEmpty {
      emptyStateView(emptyState)
        .id(emptyState)
        .transition(.opacity)
    } else {
      results
        .transition(.opacity)
    }
  }

  @ViewBuilder
  private func emptyStateView(_ state: ReaderSearchEmptyState) -> some View {
    if let systemImage = state.systemImage, let title = state.title {
      ContentUnavailableView {
        Label(title, systemImage: systemImage)
      } description: {
        Text(state.message)
      }
      .foregroundStyle(theme.palette.secondaryForegroundColor)
    } else {
      ProgressView {
        Text(state.message)
          .foregroundStyle(theme.palette.secondaryForegroundColor)
      }
      .tint(theme.palette.accentColor)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private var results: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(Array(model.hits.enumerated()), id: \.element.id) { index, hit in
          ReaderSearchResultRow(
            chapterTitle: hit.chapterTitle,
            before: hit.before,
            highlight: hit.highlight,
            after: hit.after,
            theme: theme,
            onSelect: { onSelect(hit.id) }
          )
          .accessibilityIdentifier(ReaderAccessibilityID.searchRow(index))
        }

        if model.didReachHitLimit {
          Text(ReaderCopy.searchResultLimit)
            .font(WhirrTypeToken.caption.font)
            .foregroundStyle(theme.palette.secondaryForegroundColor)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(WhirrSpacing.medium)
        }

        if model.failure != nil {
          Text(ReaderCopy.searchFailed)
            .font(WhirrTypeToken.caption.font)
            .foregroundStyle(theme.palette.secondaryForegroundColor)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(WhirrSpacing.medium)
        }
      }
    }
    .scrollContentBackground(.hidden)
  }
}
