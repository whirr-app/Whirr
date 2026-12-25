import DesignSystem
import SwiftUI

/// The Reduce Ads page: the toggle, the speech model, how far analysis has got, and what the
/// feature does and does not do.
struct AdSkipSettingsView: View {
  @Bindable var model: AdSkipSettingsModel
  var store: AdSkipOfferStore = .shared
  @State private var isHowItWorksExpanded = false
  /// Its own flag, never the model's: the player's offer may raise the same sheet.
  @State private var isShowingSetup = false

  var body: some View {
    Form {
      settingSection
      explanationSection(AdSkipSettingsCopy.whatToExpect, rows: AdSkipSettingsCopy.limitRows)
      explanationSection(
        AdSkipSettingsCopy.whenItGetsItWrong, rows: AdSkipSettingsCopy.whenItGetsItWrongRows)
      howItWorksSection
      // Offered with the setting off too: turning it off keeps what was learned.
      Section {
        Button(AdSkipSettingsCopy.forget, role: .destructive) { model.isConfirmingForget = true }
      }
    }
    .formStyle(.grouped)
    .navigationTitle(AdSkipSettingsCopy.title)
    .navigationBarTitleDisplayMode(.inline)
    .task { await model.followProgress() }
    .adSkipDownloadConfirmation(
      isPresented: $model.isConfirmingDownload,
      onConfirm: { model.confirmDownload(allowingCellular: $0) },
      onCancel: { model.cancelDownloadConfirmation() }
    )
    .sheet(isPresented: $isShowingSetup) {
      AdSkipSetupSheet(origin: .settings, settings: model, store: store)
        .adaptiveSheetPresentation(role: .form, compactDetents: [.large])
    }
    .alert(AdSkipSettingsCopy.forgetTitle, isPresented: $model.isConfirmingForget) {
      Button(AdSkipSettingsCopy.cancel, role: .cancel) {}
      Button(AdSkipSettingsCopy.forget, role: .destructive) { model.confirmForget() }
    } message: {
      Text(AdSkipSettingsCopy.forgetMessage)
    }
  }

  private var settingSection: some View {
    Section {
      Toggle(
        AdSkipSettingsCopy.title,
        // Reads on while the setup sheet is up, as it does while the download prompt is.
        isOn: Binding(get: { model.isToggleOn || isShowingSetup }, set: setToggle)
      )
      .tint(AppChrome.brandTint)
      assetRow
      if model.isEnabled {
        AdSkipChoiceToggle(
          title: AdSkipSettingsCopy.onlyWhileCharging,
          reason: AdSkipSettingsCopy.onlyWhileChargingDetail,
          isOn: Binding(
            get: { model.isOnlyWhileCharging }, set: { model.setOnlyWhileCharging($0) }))
        AdSkipChoiceToggle(
          title: AdSkipSettingsCopy.transcribeOvernight,
          reason: AdSkipSettingsCopy.transcribeOvernightDetail,
          isOn: Binding(
            get: { model.isTranscribingOvernight }, set: { model.setTranscribeOvernight($0) }))
      }
      if model.isEnabled, model.asset == .installed, let progress = model.progress {
        progressRow(
          AdSkipProgressCopy.status(for: progress, pauseReason: model.pauseReason),
          transcription: model.isTranscribingOvernight
            ? AdSkipProgressCopy.transcription(model.transcribed, isCharging: model.isCharging)
            : nil)
      }
    } footer: {
      Text(AdSkipSettingsCopy.privacyFootnote)
    }
  }

  private func setToggle(_ on: Bool) {
    if AdSkipSetupPresentation.presentsFromSettings(
      turningOn: on, hasChosenSetting: store.hasChosenSetting)
    {
      isShowingSetup = true
    } else {
      model.setToggle(on)
    }
  }

  private func progressRow(_ status: AdSkipProgressCopy.Status, transcription: String?)
    -> some View
  {
    VStack(alignment: .leading, spacing: 2) {
      Text(status.title)
        .monospacedDigit()
      if let detail = status.detail {
        Text(detail)
          .font(.footnote)
          .foregroundStyle(.secondary)
      }
      if let transcription {
        Text(transcription)
          .font(.footnote)
          .monospacedDigit()
          .foregroundStyle(.secondary)
      }
    }
    .accessibilityElement(children: .combine)
  }

  private func explanationSection(
    _ title: String, rows: [(title: String, detail: String?, systemImage: String)]
  ) -> some View {
    Section {
      AdSkipExplanationRow.rows(rows)
    } header: {
      Text(title)
    }
  }

  /// Collapsed by default: the mechanism is the least-needed content, and a remembered-open
  /// disclosure would quietly grow the page again.
  private var howItWorksSection: some View {
    Section {
      DisclosureGroup(isExpanded: $isHowItWorksExpanded) {
        AdSkipExplanationRow.rows(AdSkipSettingsCopy.howItWorksRows)
      } label: {
        Text(AdSkipSettingsCopy.howItWorks)
      }
    }
  }

  @ViewBuilder
  private var assetRow: some View {
    switch model.asset {
    case .waitingForWiFi:
      Label(AdSkipSettingsCopy.waitingForWiFi, systemImage: "wifi")
        .foregroundStyle(.secondary)
    case .downloading(let fraction) where model.isEnabled:
      VStack(alignment: .leading, spacing: WhirrSpacing.xSmall) {
        Text(AdSkipSettingsCopy.downloading)
          .foregroundStyle(.secondary)
        if let fraction {
          ProgressView(value: fraction)
        } else {
          ProgressView()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      .accessibilityElement(children: .combine)
    case .failed where model.isEnabled:
      VStack(alignment: .leading, spacing: WhirrSpacing.xSmall) {
        Label(AdSkipSettingsCopy.failed, systemImage: "exclamationmark.triangle")
          .foregroundStyle(.secondary)
        Button(AdSkipSettingsCopy.retry) { model.retry() }
      }
    case .notInstalled where model.isEnabled:
      Button(AdSkipSettingsCopy.download) { model.isConfirmingDownload = true }
    default:
      EmptyView()
    }
  }
}
