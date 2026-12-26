import AppModel
import AuthenticationServices
import DesignSystem
import Foundation
import SwiftUI
import SyncEngine

/// Setup and login. State-specific messages come from `SetupFlowModel.State.copyText`; this view
/// switches over the state to decide which fields and messages to show, then forwards submitted
/// values back into the model.
struct SetupFlowView: View {
  /// The flow's tint. Whirr's navy, not the neutral `AppChrome.tint`, whose near-white dark
  /// appearance would leave prominent buttons relying on `AppChrome.onTint` for legibility.
  static let tint = AppChrome.brandTint

  @Bindable var model: SetupFlowModel

  let onLoggedOut: () -> Void
  var isResumingLibraries = false

  /// Setup's entry into the device-local mode. Nil hides the control, as in Settings › Add address
  /// and the setup flow opened from Settings. Returns false when setup stays on screen.
  var onUsePodcastsOnly: ((String?) async -> Bool)? = nil

  @State private var draft = SetupDraft()
  @State private var choseServer = false
  @State private var isConfirmingSignOut = false
  @State private var isShowingSignOutFailure = false
  @FocusState private var focusedField: SetupFlowField?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession

  var body: some View {
    ZStack {
      ambientBackground

      switch entry.surface(step: step, choseServer: choseServer) {
      case .welcome:
        if let onUsePodcastsOnly {
          SetupWelcomeView(
            model: model,
            connect: { server in
              if let server, let address = ServerAddressInput(text: server, defaultScheme: .https) {
                draft.serverAddress = address.displayAddress
                draft.scheme = SetupServerScheme(address.scheme)
              }
              choseServer = true
            }, openPodcasts: onUsePodcastsOnly)
        }
      case .resuming:
        progressView(label: "Finding your libraries")
      case .form(let back):
        VStack(spacing: 0) {
          SetupBrandHeader(title: "Whirr")
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
            .padding(.top, SetupFlowLayout.contentTopPadding)
            .padding(.horizontal, WhirrSpacing.large)
            .overlay(alignment: .topLeading) {
              if back { backButton }
            }
          setupForm
        }
      }

      // Covers the form rather than sitting in its row, so the success state is the whole screen.
      if step == .success {
        SetupSuccessView(
          animates: SetupFlowMotion.animatesSuccessMark(reduceMotion: reduceMotion),
          title: stateTitle
        )
        .transition(.opacity)
      }
    }
    .animation(SetupFlowMotion.stepAnimation(reduceMotion: reduceMotion), value: step == .success)
    .tint(Self.tint)
    // Setup's discovery failure is only reachable once an account exists, so signing out here
    // destroys what Settings' logout destroys and asks in the same words.
    .alert(SettingsCopy.logoutTitle, isPresented: $isConfirmingSignOut) {
      Button(SettingsCopy.cancel, role: .cancel) {}
      Button(SettingsCopy.confirmLogout, role: .destructive) {
        Task { await attemptSignOut() }
      }
      .disabled(model.isSigningOut)
    } message: {
      Text(model.logoutMessage)
    }
    .alert(SettingsCopy.logoutFailedTitle, isPresented: $isShowingSignOutFailure) {
      Button(SettingsCopy.cancel, role: .cancel) {}
      Button(SettingsCopy.retryLogout) {
        Task { await attemptSignOut() }
      }
      .disabled(model.isSigningOut)
    } message: {
      Text(SettingsCopy.logoutFailedMessage)
    }
    .sensoryFeedback(trigger: model.state) { old, new in
      SetupFlowHaptics.feedback(from: old, to: new)
    }
    .onChange(of: model.state) { _, newState in
      // Focus assignment already participates in the system keyboard transaction, so no explicit
      // animation here: it would overlap a whole-form animation and the scroll below.
      switch newState {
      case .needsCredentials:
        // An SSO-only server leads with a button, not a field, unless the user chose a token. On
        // plain HTTP it offers no button, so the token is the only way in.
        if newState.offersPasswordSignIn == false && newState.offersSingleSignOn == false {
          draft.credentialMode = .apiToken
        }
        if newState.offersPasswordSignIn || draft.credentialMode == .apiToken {
          focusedField = draft.credentialMode == .apiToken ? .apiToken : .username
        } else {
          focusedField = nil
        }
      case .authenticated, .validatingServer, .loggingIn, .loadingLibraries, .savingLibrarySelection:
        focusedField = nil
      default:
        break
      }
    }
  }

  private var ambientBackground: some View {
    WhirrColorToken.groupedSurface.color
      .ignoresSafeArea()
  }

  private var entry: SetupEntry {
    if isResumingLibraries { return .resuming }
    return onUsePodcastsOnly == nil ? .serverOnly : .welcome
  }

  private var backButton: some View {
    Button {
      focusedField = nil
      model.cancel()
      // The welcome branch unmounts ServerURLFields, including its local disclosure and errors.
      draft = SetupDraft()
      choseServer = false
    } label: {
      Image(systemName: "chevron.left")
        .font(.body.weight(.semibold))
        .frame(width: WhirrMetric.minimumTouchTarget, height: WhirrMetric.minimumTouchTarget)
        .contentShape(Circle())
    }
    .buttonStyle(.glass)
    .buttonBorderShape(.circle)
    .accessibilityLabel("Back to Welcome")
    .accessibilityIdentifier("setup.backToWelcome")
    .padding(.leading, WhirrSpacing.medium)
  }

  private var setupForm: some View {
    switch SetupFlowLayout.contentPresentation {
    case .groupedForm:
      ScrollViewReader { scrollProxy in
        Form {
          Section {
            stateHeader
              .frame(maxWidth: .infinity)
              .padding(.vertical, WhirrSpacing.small)
              .listRowBackground(Color.clear)
              .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
          }

          Section {
            // The step's own identity and fade, scoped to this row: only a change of step
            // animates, so keyboard and scroll changes elsewhere in the Form stay out of it. The
            // ZStack keeps the row itself stable, so the fields' scroll targets stay inside it.
            ZStack {
              fields
                .id(step)
                .transition(.opacity)
            }
            .animation(SetupFlowMotion.stepAnimation(reduceMotion: reduceMotion), value: step)
          }
          .listRowInsets(
            EdgeInsets(
              top: WhirrSpacing.xSmall,
              leading: WhirrSpacing.small,
              bottom: WhirrSpacing.xSmall,
              trailing: WhirrSpacing.small
            )
          )
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(WhirrColorToken.groupedSurface.color.ignoresSafeArea())
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity)
        .scrollDismissesKeyboard(.interactively)
        // No broad animation here: it makes every Form descendant join state changes while the
        // keyboard and scroll position move. The scroll holds the only custom transaction.
        .task(id: focusedField) {
          let field = focusedField
          guard let field else { return }
          await Task.yield()
          guard Task.isCancelled == false, focusedField == field else { return }
          withAnimation(SetupFlowMotion.focusScrollAnimation(reduceMotion: reduceMotion)) {
            scrollProxy.scrollTo(field, anchor: SetupFlowLayout.scrollAnchor(for: field))
          }
        }
      }
    }
  }

  private var stateHeader: some View {
    VStack(spacing: WhirrSpacing.xSmall) {
      if let serverName {
        Label(serverName, systemImage: "checkmark.circle.fill")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.tint)
          .lineLimit(1)
      }

      Text(stateTitle)
        .font(.title2.weight(.bold))
        .multilineTextAlignment(.center)
        .contentTransition(.opacity)

      if let stateMessage {
        Text(stateMessage)
          .font(WhirrTypeToken.body.font)
          .foregroundStyle(
            isError ? WhirrColorToken.errorText.color : WhirrColorToken.textSecondary.color
          )
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier(model.state.copyKey)
          .transition(.opacity)
      }

      if let suggestion = model.state.serverSuggestion {
        suggestionButton(suggestion)
      }
    }
    .animation(SetupFlowMotion.stepAnimation(reduceMotion: reduceMotion), value: step)
  }

  /// At most one alternative address after a failed check. Tapping it fills the field and menu,
  /// so the user sees what is tried, and checks it with the headers the failed attempt used.
  private func suggestionButton(_ suggestion: ServerAddressSuggestion) -> some View {
    Button {
      guard case .serverValidationFailed(_, let customHeaders, _) = model.state else { return }
      draft.serverAddress = suggestion.address.displayAddress
      draft.scheme = SetupServerScheme(suggestion.address.scheme)
      focusedField = nil
      Task { await model.submitServerURL(suggestion.address.url, customHeaders: customHeaders) }
    } label: {
      Text(suggestion.title)
        .font(.subheadline.weight(.semibold))
    }
    .buttonStyle(.borderless)
    .padding(.top, WhirrSpacing.xSmall)
    .accessibilityIdentifier("setup.serverSuggestion")
  }

  private var step: SetupFlowStep { SetupFlowStep(model.state) }

  @ViewBuilder
  private var fields: some View {
    switch model.state {
    case .idle, .serverValidationFailed:
      serverURLFields
    case .validatingServer:
      progressView(label: "Checking server")
    case .needsCredentials, .loginFailed:
      credentialsFields
    case .loggingIn:
      progressView(label: "Signing in")
    case .loadingLibraries:
      progressView(label: "Finding your libraries")
    case .choosingLibraries(let libraries, let selectedIDs):
      SetupLibrarySelectionFields(
        libraries: libraries, selectedIDs: selectedIDs,
        onToggle: model.toggleLibrarySelection,
        onContinue: { Task { await model.continueLibrarySelection() } })
    case .savingLibrarySelection:
      progressView(label: "Saving your library choices")
    case .libraryDiscoveryFailed:
      VStack(spacing: WhirrSpacing.small) {
        Button("Try Again") { Task { await model.retry() } }
          .buttonStyle(.borderedProminent)
          .buttonBorderShape(.capsule)
          .disabled(model.isSigningOut)
          .accessibilityIdentifier("setup.libraryDiscovery.retry")
        Button(SettingsCopy.confirmLogout, role: .destructive) { isConfirmingSignOut = true }
          .disabled(model.isSigningOut)
          .accessibilityIdentifier("setup.libraryDiscovery.signOut")
      }
    case .authenticated:
      // `SetupSuccessView` covers the whole screen in this state.
      EmptyView()
    }
  }

  private func attemptSignOut() async {
    if await model.signOut() == false {
      isShowingSignOutFailure = true
    } else {
      onLoggedOut()
    }
  }

  private var serverURLFields: some View {
    ServerURLFields(
      draft: draft, focusedField: $focusedField, onSubmit: submitServer,
      makeNetworkScan: ServerScanModel.production)
  }

  private var credentialsFields: some View {
    CredentialsFields(
      draft: draft,
      model: model,
      focusedField: $focusedField,
      onSubmit: submitCredentials,
      onSingleSignOn: submitSingleSignOn,
      onUseADifferentServer: {
        draft.forgetServerScopedSecrets()
        model.cancel()
        focusedField = .server
      }
    )
  }

  private func progressView(label: String) -> some View {
    HStack(spacing: WhirrSpacing.small) {
      ProgressView()
      Text(label)
        .font(.subheadline.weight(.medium))
        .foregroundStyle(WhirrColorToken.textSecondary.color)
    }
    .frame(minHeight: WhirrMetric.minimumTouchTarget)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(label)
  }

  private var stateTitle: String {
    switch model.state {
    case .idle, .serverValidationFailed:
      return isError ? "Let’s try that again" : "Connect your library"
    case .validatingServer:
      return "Finding your shelf"
    case .needsCredentials, .loginFailed:
      return isError ? "Couldn’t sign you in" : SetupFlowCopy.credentialsTitle
    case .loggingIn, .loadingLibraries:
      return "Opening your library"
    case .choosingLibraries:
      return "Choose Libraries"
    case .savingLibrarySelection:
      return "Saving your choices"
    case .authenticated:
      return "You’re all set"
    case .libraryDiscoveryFailed:
      return "Couldn’t load libraries"
    }
  }

  private var serverName: String? {
    let serverURL: URL?
    switch model.state {
    case .needsCredentials(let server), .loggingIn(let server, _), .loginFailed(let server, _):
      serverURL = server.serverURL
    default:
      serverURL = nil
    }
    return serverURL?.host()
  }

  private var stateMessage: String? {
    // The title already carries the credentials step; keep its supporting copy quiet unless the
    // server's sign-in methods need explaining.
    if case .needsCredentials = model.state { return model.state.credentialsNotice }
    return model.state.copyText
  }

  private var isError: Bool {
    switch model.state {
    case .serverValidationFailed, .loginFailed, .libraryDiscoveryFailed:
      return true
    default:
      return false
    }
  }

  private func submitServer(customHeaders: [String: String]) {
    guard draft.serverAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { return }
    focusedField = nil
    guard let input = ServerAddressInput(text: draft.serverAddress, defaultScheme: draft.scheme.addressScheme)
    else {
      model.rejectServerAddress(customHeaders: customHeaders)
      return
    }
    // The field shows the address actually checked, so a pasted browser address visibly becomes
    // its server base and the menu shows the scheme it carried.
    draft.serverAddress = input.displayAddress
    draft.scheme = SetupServerScheme(input.scheme)
    Task { await model.submitServerURL(input.url, customHeaders: customHeaders) }
  }

  private func submitSingleSignOn() {
    focusedField = nil
    let browser = SingleSignOnBrowser(session: webAuthenticationSession)
    Task {
      if case .loginFailed = model.state {
        await model.retry()
      }
      await model.submitSingleSignOn(using: browser)
    }
  }

  private func submitCredentials() {
    if draft.credentialMode == .apiToken {
      guard model.apiToken.isEmpty == false else { return }
      focusedField = nil
      Task {
        if case .loginFailed = model.state {
          await model.retry()
        }
        await model.submitAPIToken()
      }
      return
    }

    let username = draft.username.trimmingCharacters(in: .whitespacesAndNewlines)
    guard username.isEmpty == false, model.password.isEmpty == false else { return }

    focusedField = nil
    Task {
      if case .loginFailed = model.state {
        await model.retry()
      }
      await model.submitCredentials(username: draft.username)
    }
  }
}
