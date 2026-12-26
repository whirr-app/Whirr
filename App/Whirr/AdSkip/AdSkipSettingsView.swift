import DesignSystem
import SwiftUI

/// The Reduce Ads page: the toggle, the speech model, how far analysis has got, and what the
/// feature does and does not do.
struct AdSkipSettingsView: View {
  @Bindable var model: AdSkipSettingsModel
  var store: AdSkipOfferStore = .shared
  @State private var playback = AdSkipExamplePlayback()
  @State private var isShowingSetup = false

  var body: some View {
    Form {
      Section {
        VStack(spacing: 8) {
          AdSkipExample(playback: $playback)
          Text(AdSkipSettingsCopy.introduction)
            .font(.subheadline)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
      }
      settingSection
      if model.isEnabled {
        Section {
          AdSkipChoiceToggle(
            title: AdSkipSettingsCopy.playSound,
            reason: AdSkipSettingsCopy.soundHint,
            isOn: Binding(get: { model.isSoundEnabled }, set: model.setSoundEnabled))
        }
        backgroundSection
      }
      Section {
        NavigationLink {
          AdSkipAboutView(model: model)
        } label: {
          Label(AdSkipSettingsCopy.about, systemImage: "info.circle")
        }
      } footer: {
        Text(AdSkipSettingsCopy.undoTip)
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
  }

  private var settingSection: some View {
    Section {
      Toggle(
        AdSkipSettingsCopy.title,
        isOn: Binding(get: { model.isToggleOn || isShowingSetup }, set: setToggle)
      )
      .tint(AppChrome.brandTint)
      assetRow
    } footer: {
      if let status = model.analysisStatus {
        progressRow(status)
      }
    }
  }

  private var backgroundSection: some View {
    Section {
      AdSkipChoiceToggle(
        title: AdSkipSettingsCopy.onlyWhileCharging,
        reason: AdSkipSettingsCopy.chargingHint,
        isOn: Binding(get: { model.isOnlyWhileCharging }, set: model.setOnlyWhileCharging))
      AdSkipChoiceToggle(
        title: AdSkipSettingsCopy.transcribeOvernight,
        reason: AdSkipSettingsCopy.overnightHint,
        isOn: Binding(get: { model.isTranscribingOvernight }, set: model.setTranscribeOvernight))
    } header: {
      Text(AdSkipSettingsCopy.backgroundChecks)
    } footer: {
      Text(AdSkipSettingsCopy.privacy)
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

  private func progressRow(_ status: AdSkipProgressCopy.Status) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 5) {
        if status.isComplete {
          Image(systemName: "checkmark.circle")
            .foregroundStyle(AppChrome.brandTint)
            .accessibilityHidden(true)
        }
        Text(status.title).monospacedDigit()
      }
      if let detail = status.detail {
        Text(detail)
          .font(.footnote)
          .foregroundStyle(.secondary)
      }
    }
    .accessibilityElement(children: .combine)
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

struct AdSkipAboutView: View {
  @Bindable var model: AdSkipSettingsModel

  var body: some View {
    Form {
      Section(AdSkipSettingsCopy.whatToExpect) {
        AdSkipExplanationRow.rows(AdSkipSettingsCopy.limitRows)
      }
      Section {
        AdSkipExplanationRow.rows(AdSkipSettingsCopy.howItWorksRows)
      } header: {
        Text(AdSkipSettingsCopy.howItWorks)
      } footer: {
        if let count = model.transcriptionStatus {
          Text(count).monospacedDigit()
        }
      }
      Section(AdSkipSettingsCopy.correctASkip) {
        AdSkipExplanationRow.rows(AdSkipSettingsCopy.correctionRows)
      }
      // Turning the feature off preserves learned ads and corrections.
      Section {
        Button(AdSkipSettingsCopy.forget, role: .destructive) { model.isConfirmingForget = true }
      }
    }
    .formStyle(.grouped)
    .navigationTitle(AdSkipSettingsCopy.about)
    .navigationBarTitleDisplayMode(.inline)
    .task { await model.followProgress() }
    .alert(AdSkipSettingsCopy.forgetTitle, isPresented: $model.isConfirmingForget) {
      Button(AdSkipSettingsCopy.cancel, role: .cancel) {}
      Button(AdSkipSettingsCopy.forget, role: .destructive) { model.confirmForget() }
    } message: {
      Text(AdSkipSettingsCopy.forgetMessage)
    }
  }
}
