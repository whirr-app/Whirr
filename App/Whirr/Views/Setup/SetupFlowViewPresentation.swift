import AppModel
import DesignSystem
import SwiftUI

struct SetupHeaderActionPresentation: Equatable {
  let title: String
  let systemImage: String
  let role: MediaActionRole

  var buttonRole: ButtonRole? {
    role == .destructive ? .destructive : nil
  }
}

extension SetupFlowLayout {
  static let deleteHeaderAction = SetupHeaderActionPresentation(
    title: "Delete", systemImage: "trash", role: .destructive)
}

enum SetupFlowMotion {
  nonisolated static func focusScrollAnimation(reduceMotion: Bool) -> Animation? {
    reduceMotion ? nil : .smooth(duration: 0.3)
  }

  /// The fade between setup steps. A fade carries no movement, so Reduce Motion keeps a short one
  /// rather than a cut.
  nonisolated static func stepAnimation(reduceMotion: Bool) -> Animation {
    reduceMotion ? .easeInOut(duration: 0.15) : .smooth(duration: 0.3)
  }

  /// Whether the success checkmark grows in and draws itself. Under Reduce Motion it is shown
  /// whole and only the screen's fade remains.
  nonisolated static func animatesSuccessMark(reduceMotion: Bool) -> Bool {
    reduceMotion == false
  }

  /// How long "You're all set" stays before the shell replaces it: long enough for the checkmark
  /// to finish drawing (about 0.55 s) and then be seen whole.
  nonisolated static let successHold: Duration = .milliseconds(1_200)
}

/// What the form's step section shows, coarser than `SetupFlowModel.State`. A failed check stays
/// on the step that failed, so its fields keep their identity, focus and typed text instead of
/// being faded out and rebuilt; only a real change of step transitions.
nonisolated enum SetupFlowStep: Hashable {
  case serverEntry
  case checkingServer
  case credentials
  case signingIn
  case findingLibraries
  case choosingLibraries
  case savingLibraries
  case discoveryFailed
  case success

  init(_ state: SetupFlowModel.State) {
    switch state {
    case .idle, .serverValidationFailed: self = .serverEntry
    case .validatingServer: self = .checkingServer
    case .needsCredentials, .loginFailed: self = .credentials
    case .loggingIn: self = .signingIn
    case .loadingLibraries: self = .findingLibraries
    case .choosingLibraries: self = .choosingLibraries
    case .savingLibrarySelection: self = .savingLibraries
    case .libraryDiscoveryFailed: self = .discoveryFailed
    case .authenticated: self = .success
    }
  }
}

/// A pending library selection can still have an idle model on the first frame.
nonisolated enum SetupEntry {
  case welcome, serverOnly, resuming

  enum Surface: Equatable {
    case welcome, resuming
    case form(back: Bool)
  }

  func surface(step: SetupFlowStep, choseServer: Bool) -> Surface {
    guard step == .serverEntry else { return .form(back: false) }
    switch self {
    case .serverOnly: return .form(back: false)
    case .resuming: return .resuming
    case .welcome: return choseServer ? .form(back: true) : .welcome
    }
  }
}

enum SetupFlowLayout {
  nonisolated enum Region: Hashable {
    case brandHeader
    case form
  }

  nonisolated enum ContentPresentation: Hashable {
    case groupedForm
  }

  nonisolated enum CredentialPresentation {
    case compactForm
  }

  nonisolated enum HeaderValueFieldPresentation {
    case secure
  }

  static let contentTopPadding: CGFloat = WhirrSpacing.small
  static let fixedRegions: Set<Region> = [.brandHeader]
  static let scrollableRegions: Set<Region> = [.form]
  static let contentPresentation = ContentPresentation.groupedForm
  static let credentialPresentation = CredentialPresentation.compactForm
  static let headerValueFieldPresentation = HeaderValueFieldPresentation.secure

  static func scrollAnchor(for field: SetupFlowField) -> UnitPoint {
    switch field {
    case .server, .username:
      return .center
    case .password, .apiToken:
      return UnitPoint(x: 0.5, y: 0.72)
    }
  }
}
