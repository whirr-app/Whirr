import SwiftUI

// All copy on these views comes from the caller (AppModel state, in the App target), so no
// user-facing string literals live in this file. `systemImage` is an SF Symbol identifier,
// not localised copy, and is likewise supplied by the caller.

/// A busy/loading placeholder for a screen or section.
public struct LoadingStateView: View {
  let message: String

  public init(message: String) {
    self.message = message
  }

  public var body: some View {
    VStack(spacing: WhirrSpacing.small) {
      ProgressView()
      Text(message)
        .font(WhirrTypeToken.body.font)
        .foregroundStyle(WhirrColorToken.textSecondary.color)
    }
    .padding(WhirrSpacing.large)
  }
}

/// A static prompt for a state where nothing is loading and nothing has failed, such as a query
/// too short to search. No spinner, so it never reads as a hang.
public struct HintStateView: View {
  let message: String
  let systemImage: String?

  public init(message: String, systemImage: String? = nil) {
    self.message = message
    self.systemImage = systemImage
  }

  public var body: some View {
    VStack(spacing: WhirrSpacing.small) {
      if let systemImage {
        Image(systemName: systemImage)
          .font(WhirrTypeToken.title.font)
          .foregroundStyle(WhirrColorToken.textSecondary.color)
          .accessibilityHidden(true)
      }
      Text(message)
        .font(WhirrTypeToken.body.font)
        .foregroundStyle(WhirrColorToken.textSecondary.color)
        .multilineTextAlignment(.center)
    }
    .padding(WhirrSpacing.large)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// The footer of a paged list while another page is coming. It always takes one touch target's
/// height, so rows above it never shift as it comes and goes, and it fades in rather than popping.
/// `onAppear` is the caller's page request, made as the footer scrolls into view.
public struct LoadMoreIndicator: View {
  let accessibilityLabel: String
  let onAppear: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isShown = false

  public init(accessibilityLabel: String, onAppear: @escaping () -> Void) {
    self.accessibilityLabel = accessibilityLabel
    self.onAppear = onAppear
  }

  public static let height = WhirrMetric.minimumTouchTarget

  public var body: some View {
    ProgressView()
      .opacity(isShown ? 1 : 0)
      .frame(maxWidth: .infinity, minHeight: Self.height)
      .accessibilityLabel(accessibilityLabel)
      .onAppear {
        withAnimation(StateMotion.crossfade(reduceMotion: reduceMotion)) { isShown = true }
        onAppear()
      }
  }
}

/// Shown when a screen or section has nothing to display.
public struct EmptyStateView: View {
  let title: String
  let message: String
  let systemImage: String
  let actionLabel: String?
  let action: (() -> Void)?
  /// A quieter second action beneath the first, drawn only beside a primary action.
  let secondaryActionLabel: String?
  let secondaryAction: (() -> Void)?

  /// The one-action form. Kept separate from the two-action initializer so a trailing closure
  /// still binds to `action`.
  public init(
    title: String,
    message: String,
    systemImage: String,
    actionLabel: String? = nil,
    action: (() -> Void)? = nil
  ) {
    self.init(
      title: title, message: message, systemImage: systemImage, actionLabel: actionLabel,
      action: action, secondaryActionLabel: nil, secondaryAction: nil)
  }

  public init(
    title: String,
    message: String,
    systemImage: String,
    actionLabel: String?,
    action: (() -> Void)?,
    secondaryActionLabel: String?,
    secondaryAction: (() -> Void)?
  ) {
    self.title = title
    self.message = message
    self.systemImage = systemImage
    self.actionLabel = actionLabel
    self.action = action
    self.secondaryActionLabel = secondaryActionLabel
    self.secondaryAction = secondaryAction
  }

  public var hasAction: Bool { actionLabel != nil && action != nil }

  public var body: some View {
    if let actionLabel, let action {
      ContentUnavailableView {
        Label(title, systemImage: systemImage)
      } description: {
        Text(message)
      } actions: {
        // Filled and bordered, so actions never read as more description text under the app's
        // monochrome tint. A prominent style paints its label white whatever the tint, and that
        // tint is near-white in dark appearance, so the label takes the inverse ink: the
        // background tracks the tint in both appearances (as `AppChrome.onTint` does).
        Button(actionLabel, action: action)
          .buttonStyle(.borderedProminent)
          .foregroundStyle(.background)
        if let secondaryActionLabel, let secondaryAction {
          Button(secondaryActionLabel, action: secondaryAction)
            .buttonStyle(.bordered)
        }
      }
    } else {
      ContentUnavailableView {
        Label(title, systemImage: systemImage)
      } description: {
        Text(message)
      }
    }
  }
}

/// Shown when a screen or section failed to load, with an optional retry action.
public struct ErrorStateView: View {
  let title: String
  let message: String
  let systemImage: String
  let retryTitle: String?
  let retryAction: (() -> Void)?

  public init(
    title: String,
    message: String,
    systemImage: String,
    retryTitle: String? = nil,
    retryAction: (() -> Void)? = nil
  ) {
    self.title = title
    self.message = message
    self.systemImage = systemImage
    self.retryTitle = retryTitle
    self.retryAction = retryAction
  }

  public var body: some View {
    ContentUnavailableView {
      Label(title, systemImage: systemImage)
    } description: {
      Text(message)
    } actions: {
      if let retryTitle, let retryAction {
        Button(retryTitle, action: retryAction)
      }
    }
  }
}
