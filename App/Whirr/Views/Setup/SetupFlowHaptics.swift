import AppModel
import SwiftUI

/// Haptics at the outcome of each setup step. A failure fires on arrival and finishing fires once.
/// The steps in between stay silent, because the spinner already shows them and a tap on each one
/// would make sign-in buzz three times.
enum SetupFlowHaptics {
  static func feedback(
    from old: SetupFlowModel.State, to new: SetupFlowModel.State
  ) -> SensoryFeedback? {
    guard old != new else { return nil }
    switch new {
    case .authenticated:
      return .success
    case .serverValidationFailed, .loginFailed, .libraryDiscoveryFailed:
      return .error
    case .idle, .validatingServer, .needsCredentials, .loggingIn, .loadingLibraries,
      .choosingLibraries, .savingLibrarySelection:
      return nil
    }
  }
}
