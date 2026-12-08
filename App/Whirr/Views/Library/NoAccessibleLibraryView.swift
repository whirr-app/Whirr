import AppModel
import DesignSystem
import SwiftUI

nonisolated enum NoAccessibleLibraryViewPresentation {
  enum Action: Hashable {
    case retry
    case chooseLibraries
    case signOut
  }

  static let actions: [Action] = [.retry, .chooseLibraries, .signOut]

  static func actions(isNoAccessibleLibrary: Bool, canChooseLibraries: Bool) -> [Action] {
    guard isNoAccessibleLibrary else { return [] }
    return canChooseLibraries ? actions : [.retry, .signOut]
  }

  /// The button whose work is running, which shows the progress in place of its title so the
  /// layout never shifts. Nil while idle.
  static func progressAction(isRetrying: Bool, isSigningOut: Bool) -> Action? {
    if isSigningOut { return .signOut }
    return isRetrying ? .retry : nil
  }

  /// Retry is the one prominent action; the escape routes are bordered beneath it.
  static func isProminent(_ action: Action) -> Bool {
    action == .retry
  }
}

/// The authenticated-but-empty account escape surface. It keeps the account signed in while a
/// retry is useful, and sends sign-out through the same confirmed removal path as Settings.
struct NoAccessibleLibraryView: View {
  static let retryTitle = "Retry"
  static let chooseLibrariesTitle = "Choose Libraries"
  static let signOutTitle = "Sign Out and Change Server"

  let canChooseLibraries: Bool
  let onRetry: () async -> Void
  let onChooseLibraries: () -> Void
  let onSignOut: () async -> Bool

  @State private var isRetrying = false
  @State private var isSigningOut = false
  @State private var isConfirmingSignOut = false
  @State private var isShowingSignOutFailure = false

  var body: some View {
    VStack(spacing: WhirrSpacing.medium) {
      ContentUnavailableView {
        Label("No Library Available", systemImage: "books.vertical")
      } description: {
        Text("This account does not have access to a library on the current server.")
      }

      VStack(spacing: WhirrSpacing.small) {
        ForEach(
          NoAccessibleLibraryViewPresentation.actions(
            isNoAccessibleLibrary: true, canChooseLibraries: canChooseLibraries),
          id: \.self
        ) { action in
          styled(button(for: action), prominent: NoAccessibleLibraryViewPresentation.isProminent(action))
            .disabled(isRetrying || isSigningOut)
        }
      }
      .frame(maxWidth: 360)
    }
    .padding(WhirrSpacing.large)
    .alert("Sign Out and Change Server?", isPresented: $isConfirmingSignOut) {
      Button("Cancel", role: .cancel) {}
      Button("Sign Out", role: .destructive) {
        Task { await attemptSignOut() }
      }
      .disabled(isSigningOut)
    } message: {
      Text("Your account and its local data will be removed before returning to server setup.")
    }
    .alert(SettingsCopy.logoutFailedTitle, isPresented: $isShowingSignOutFailure) {
      Button(SettingsCopy.cancel, role: .cancel) {}
      Button(SettingsCopy.retryLogout) {
        Task { await attemptSignOut() }
      }
      .disabled(isSigningOut)
    } message: {
      Text(SettingsCopy.logoutFailedMessage)
    }
  }

  @ViewBuilder
  private func styled(_ button: some View, prominent: Bool) -> some View {
    if prominent {
      button.appPrimaryCapsule()
    } else {
      button
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
    }
  }

  @ViewBuilder
  private func button(for action: NoAccessibleLibraryViewPresentation.Action) -> some View {
    switch action {
    case .retry:
      Button {
        Task {
          isRetrying = true
          await onRetry()
          isRetrying = false
        }
      } label: {
        label(Self.retryTitle, action: .retry, progressLabel: "Retrying library resolution")
      }
    case .chooseLibraries:
      Button(action: onChooseLibraries) {
        label(Self.chooseLibrariesTitle, action: .chooseLibraries, progressLabel: nil)
      }
    case .signOut:
      Button(role: .destructive) {
        isConfirmingSignOut = true
      } label: {
        label(Self.signOutTitle, action: .signOut, progressLabel: "Signing out")
      }
    }
  }

  /// The title stays laid out under the spinner, so the button keeps its size while it works.
  private func label(
    _ title: String, action: NoAccessibleLibraryViewPresentation.Action, progressLabel: String?
  ) -> some View {
    let isInProgress =
      NoAccessibleLibraryViewPresentation.progressAction(
        isRetrying: isRetrying, isSigningOut: isSigningOut) == action
    return ZStack {
      Text(title)
        .multilineTextAlignment(.center)
        .opacity(isInProgress ? 0 : 1)
      if isInProgress {
        // On the filled button the spinner takes the button's label colour, not the tint.
        ProgressView()
          .tint(NoAccessibleLibraryViewPresentation.isProminent(action) ? AppChrome.onTint : nil)
      }
    }
    .frame(maxWidth: .infinity, minHeight: WhirrMetric.minimumTouchTarget)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(isInProgress ? (progressLabel ?? title) : title)
  }

  private func attemptSignOut() async {
    guard isSigningOut == false else { return }
    isSigningOut = true
    let succeeded = await onSignOut()
    isSigningOut = false
    if succeeded == false {
      isShowingSignOutFailure = true
    }
  }
}
