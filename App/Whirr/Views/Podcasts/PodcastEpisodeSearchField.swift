import AppModel
import DesignSystem
import SwiftUI

/// Keeps episode search immediately above the status chips so both controls read as one filtering
/// group within the list's content. The capsule is glass through `GlassContainer` so it reads as
/// the same surface as Library's system search field: an opaque fill sat on the show's colour wash
/// as the one patch that refused the tint. The system drawer cannot stand in for it on the show
/// page: pushed there, it arrives open rather than collapsed until pulled, so the show page
/// reveals this field from a toolbar magnifier instead.
struct PodcastEpisodeSearchField: View {
  @Binding var query: String
  let tint: Color?
  /// Called as the field gains focus, ahead of the first keystroke.
  var onFocus: () -> Void = {}
  /// Focus the field as it appears, for a field revealed by a tap rather than always present.
  var focusesOnAppear = false
  /// Called as the field loses focus.
  var onBlur: () -> Void = {}
  @FocusState private var isFocused: Bool

  private var hasQueryText: Bool {
    query.isEmpty == false
  }

  var body: some View {
    // The single container keeps this List row unary. `GlassContainer`'s body is a `Group` over an
    // `if`, which a List otherwise flattens into its own view list, so every focus change here
    // re-diffed every episode row below it.
    ZStack {
      GlassContainer(in: Capsule()) {
        field
      }
    }
    .padding(.horizontal, WhirrSpacing.medium)
    .padding(.vertical, WhirrSpacing.small)
    .tint(tint)
  }

  private var field: some View {
    HStack(spacing: WhirrSpacing.xSmall) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(WhirrColorToken.textSecondary.color)
        .accessibilityHidden(true)

      TextField(PodcastShowListCopy.searchPrompt, text: $query)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .submitLabel(.search)
        .accessibilityIdentifier(PodcastAccessibilityID.episodeSearchField)
        .focused($isFocused)
        .onChange(of: isFocused) { _, focused in
          if focused { onFocus() } else { onBlur() }
        }
        .onAppear {
          if focusesOnAppear { isFocused = true }
        }

      if hasQueryText {
        Button {
          query = ""
        } label: {
          Image(systemName: "xmark.circle.fill")
            .foregroundStyle(WhirrColorToken.textSecondary.color)
        }
        .buttonStyle(.plain)
        .frame(width: WhirrMetric.minimumTouchTarget, height: WhirrMetric.minimumTouchTarget)
        .accessibilityLabel(PodcastShowListCopy.clearSearchLabel)
      }
    }
    .padding(.leading, WhirrSpacing.medium)
    .padding(.trailing, hasQueryText ? 0 : WhirrSpacing.medium)
    .frame(minHeight: WhirrMetric.minimumTouchTarget)
    .contentShape(Capsule())
  }
}
