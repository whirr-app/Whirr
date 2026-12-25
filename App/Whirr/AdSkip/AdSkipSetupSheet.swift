import AppModel
import DesignSystem
import SwiftUI

/// The Reduce Ads setup sheet: what the feature can and cannot do, its two switches, and Turn On.
/// Raised by the player's offer and by turning the setting on in Settings before any choice is
/// recorded. Its switches are staged until Turn On (`AdSkipSetupChoices`).
struct AdSkipSetupSheet: View {
  let origin: AdSkipSetupPresentation.Origin
  let settings: AdSkipSettingsModel
  let store: AdSkipOfferStore

  @Environment(\.dismiss) private var dismiss
  @Environment(\.adSkipSetupDependencies) private var downloadDependencies
  @State private var choices: AdSkipSetupChoices
  @State private var isDone = false
  @State private var isCommitting = false
  @State private var didDownloadsFail = false
  @State private var deferredDownloads = DeferredModel<AdSkipSetupDownloads>()

  private var downloads: AdSkipSetupDownloads? {
    downloadDependencies.map { dependencies in
      deferredDownloads.resolve { AdSkipSetupDownloads(dependencies) }
    }
  }

  init(origin: AdSkipSetupPresentation.Origin, settings: AdSkipSettingsModel, store: AdSkipOfferStore) {
    self.origin = origin
    self.settings = settings
    self.store = store
    _choices = State(initialValue: AdSkipSetupChoices(seededFrom: settings))
  }

  var body: some View {
    Form {
      header
      if isDone {
        doneSection
      } else {
        Section {
          AdSkipExplanationRow.rows(AdSkipSettingsCopy.limitRows, showsDetail: false)
        }
        choicesSection
      }
    }
    .formStyle(.grouped)
    .safeAreaInset(edge: .bottom) { buttons }
    .task { await downloads?.follow() }
    // Not Now and a swipe away are the same answer.
    .onDisappear {
      if isDone == false { AdSkipSetupPresentation.notNow(from: origin, store: store) }
    }
  }

  private var header: some View {
    Section {
      VStack(spacing: WhirrSpacing.small) {
        AdSkipSetupAnimation()
          .padding(.bottom, WhirrSpacing.small)
        Text(AdSkipSetupPresentation.title)
          .font(.title2.bold())
          .accessibilityAddTraits(.isHeader)
        Text(AdSkipSetupPresentation.subtitle)
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity)
      .listRowBackground(Color.clear)
    }
  }

  private var choicesSection: some View {
    Section {
      if let downloads, downloads.targets.isEmpty == false {
        AdSkipChoiceToggle(
          title: PodcastDownloadCopy.autoDownloadToggleTitle,
          reason: AdSkipSetupPresentation.downloadNewEpisodesDetail,
          isOn: $choices.downloadNewEpisodes)
      }
      AdSkipChoiceToggle(
        title: AdSkipSettingsCopy.onlyWhileCharging,
        reason: AdSkipSettingsCopy.onlyWhileChargingDetail,
        isOn: $choices.onlyWhileCharging)
      AdSkipChoiceToggle(
        title: AdSkipSettingsCopy.transcribeOvernight,
        reason: AdSkipSettingsCopy.transcribeOvernightDetail,
        isOn: $choices.transcribeOvernight)
    } footer: {
      Text(AdSkipSettingsCopy.privacyFootnote)
    }
  }

  /// Follows the model, so a download that finishes while the sheet is up reads as finished.
  private var doneSection: some View {
    Section {
      AdSkipExplanationRow(
        title: AdSkipSetupPresentation.doneTitle,
        detail: AdSkipSetupPresentation.doneDetail(settings.asset),
        systemImage: "checkmark.circle.fill")
      if didDownloadsFail {
        AdSkipExplanationRow(
          title: AdSkipSetupPresentation.downloadsNotTurnedOn,
          detail: PodcastDownloadCopy.actionFailed,
          systemImage: "exclamationmark.triangle")
      }
    }
  }

  private var buttons: some View {
    VStack(spacing: WhirrSpacing.xSmall) {
      if isDone {
        primaryButton(AdSkipSetupPresentation.done) { dismiss() }
      } else {
        primaryButton(AdSkipSetupPresentation.turnOn) { turnOn() }
          // A nil acceptance is unreachable in practice (the offer and Settings both need a
          // readable asset); kept safe rather than writing a setting that cannot be acted on.
          .disabled(
            isCommitting || AdSkipOfferPresentation.acceptance(for: settings.asset) == nil)
        Button(AdSkipSetupPresentation.notNow) { dismiss() }
          .font(.body.weight(.semibold))
          .frame(maxWidth: .infinity, minHeight: WhirrMetric.minimumTouchTarget)
      }
    }
    .padding(.horizontal, WhirrSpacing.large)
    .padding(.top, WhirrSpacing.small)
    .padding(.bottom, WhirrSpacing.medium)
    // Without it the form scrolls visibly under the buttons and reads as overlapping text.
    .background(.bar)
  }

  private func turnOn() {
    isCommitting = true
    Task {
      let outcome = await choices.commit(on: settings, downloads: downloads)
      isCommitting = false
      guard let outcome else { return }
      didDownloadsFail = outcome.downloadsFailed
      withAnimation { isDone = true }
    }
  }

  private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(title)
        .font(.body.weight(.semibold))
        .frame(maxWidth: .infinity, minHeight: WhirrMetric.minimumTouchTarget)
    }
    .appPrimaryCapsule()
  }
}

extension View {
  /// The expanded player's host for the setup sheet, raised through `presentAdSkipSetup`. The
  /// sheet resolves the live setting only when presented, never while the player is merely shown.
  func adSkipSetupSheet(isPresented: Binding<Bool>, accent: Color) -> some View {
    modifier(PlayerAdSkipSetupSheetModifier(isPresented: isPresented, accent: accent))
  }
}

private struct PlayerAdSkipSetupSheetModifier: ViewModifier {
  @Binding var isPresented: Bool
  let accent: Color

  @Environment(\.adSkipOfferDependencies) private var injected

  func body(content: Content) -> some View {
    content
      .environment(\.presentAdSkipSetup, AdSkipSetupPresenter { isPresented = true })
      .sheet(isPresented: $isPresented) {
        let dependencies = injected ?? .live
        AdSkipSetupSheet(origin: .offer, settings: dependencies.settings, store: dependencies.store)
          .themedSheet(accent: accent, role: .form, detents: [.large])
      }
  }
}
