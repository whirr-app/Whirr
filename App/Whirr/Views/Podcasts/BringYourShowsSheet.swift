import AppModel
import DesignSystem
import Foundation
import Persistence
import SwiftUI
import SyncEngine
import UniformTypeIdentifiers

/// The podcasts-only mode's first-entry sheet: four ways to fill an empty Home, plus Skip for Now. It
/// replaces the Podcasts introduction there and carries that sheet's no-server lede. Rows are real
/// buttons over the same models Settings uses; nothing here is a placeholder.
struct BringYourShowsSheet: View {
  let content: BringYourShowsContent
  let onDismiss: @MainActor () -> Void
  /// Dismisses this sheet first; the shell then raises its Add Podcast sheet.
  let onAddPodcast: @MainActor @Sendable () -> Void

  @State private var deferredRestore = DeferredModel<PodcastBackupRestoreModel>()
  @State private var deferredConsent = DeferredModel<PodcastCloudSyncConsentModel>()

  private var restore: PodcastBackupRestoreModel {
    deferredRestore.resolve {
      PodcastBackupComposition.makeRestoreModel(
        podcastRefreshing: content.podcastRefreshing,
        listeningStatsModel: content.listeningStatsModel)
    }
  }

  private var consent: PodcastCloudSyncConsentModel {
    deferredConsent.resolve {
      PodcastCloudSyncConsentModel(store: PodcastCloudSyncComposition.consentStore)
    }
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: WhirrSpacing.xLarge) {
        header
        rows
      }
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, WhirrSpacing.large)
      .padding(.top, WhirrSpacing.xLarge + WhirrSpacing.medium)
    }
    .safeAreaInset(edge: .bottom) { notNow }
    .podcastCloudSyncConsentAlert(model: consent)
    .task { await consent.observe() }
    .accessibilityIdentifier(ScreenAccessibilityID.bringYourShowsSheet)
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: WhirrSpacing.small) {
      Text(BringYourShowsPresentation.title)
        .font(.largeTitle.bold())
        .accessibilityAddTraits(.isHeader)
      Text(BringYourShowsPresentation.lede)
        .font(.body)
        .foregroundStyle(WhirrColorToken.textSecondary.color)
    }
  }

  private var rows: some View {
    VStack(alignment: .leading, spacing: WhirrSpacing.medium) {
      ForEach(
        BringYourShowsPresentation.rows(iCloudSyncEnabled: consent.isEnabled), id: \.self
      ) { row in
        rowView(row)
      }
    }
  }

  @ViewBuilder
  private func rowView(_ row: BringYourShowsPresentation.Row) -> some View {
    switch row {
    case .importOPML:
      BringYourShowsOPMLRow(model: content.subscriptionOPMLModel)
    case .addPodcast:
      VStack(spacing: WhirrSpacing.small) {
        Button(action: onAddPodcast) {
          Label(row.title, systemImage: row.systemImage)
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: WhirrMetric.minimumTouchTarget)
        }
        .appPrimaryCapsule()
        .accessibilityIdentifier(ScreenAccessibilityID.bringYourShowsAddPodcast)
        Text(row.detail)
          .font(.subheadline)
          .foregroundStyle(WhirrColorToken.textSecondary.color)
          .multilineTextAlignment(.center)
      }
      .padding(.bottom, WhirrSpacing.small)
    case .restoreBackup:
      BringYourShowsRestoreRow(model: restore, syncOn: consent.isEnabled)
    case .turnOnICloudSync:
      BringYourShowsActionRow(
        row: row, accessibilityIdentifier: ScreenAccessibilityID.bringYourShowsTurnOnICloudSync,
        action: { consent.requestEnabled(true) })
    }
  }

  private var notNow: some View {
    Button(action: onDismiss) {
      Text(BringYourShowsPresentation.notNow)
        .font(.body.weight(.semibold))
        .frame(maxWidth: .infinity, minHeight: WhirrMetric.minimumTouchTarget)
    }
    .buttonStyle(.borderless)
    .padding(.horizontal, WhirrSpacing.large)
    .padding(.bottom, WhirrSpacing.medium)
    .accessibilityIdentifier(ScreenAccessibilityID.bringYourShowsNotNow)
  }
}

// MARK: - Rows

private struct BringYourShowsActionRow: View {
  let row: BringYourShowsPresentation.Row
  let accessibilityIdentifier: String
  let action: @MainActor @Sendable () -> Void

  var body: some View {
    Button(action: action) {
      BringYourShowsRowLabel(row: row)
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier(accessibilityIdentifier)
  }
}

private struct BringYourShowsRowLabel: View {
  let row: BringYourShowsPresentation.Row
  var isWorking = false

  var body: some View {
    HStack(alignment: .top, spacing: WhirrSpacing.medium) {
      Image(systemName: row.systemImage)
        .font(.title3)
        .foregroundStyle(AppChrome.brandTint)
        .frame(width: WhirrSpacing.xLarge, alignment: .center)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
        Text(row.title)
          .font(.headline)
        Text(row.detail)
          .font(.subheadline)
          .foregroundStyle(WhirrColorToken.textSecondary.color)
        if let footnote = row.footnote {
          Text(footnote)
            .font(.caption)
            .foregroundStyle(WhirrColorToken.textSecondary.color)
        }
      }
      Spacer(minLength: 0)
      if isWorking {
        ProgressView()
      } else {
        Image(systemName: "chevron.right")
          .font(.footnote.weight(.semibold))
          .foregroundStyle(WhirrColorToken.textSecondary.color)
          .accessibilityHidden(true)
      }
    }
    .contentShape(Rectangle())
    .frame(minHeight: WhirrMetric.minimumTouchTarget)
    .accessibilityElement(children: .combine)
  }
}

// MARK: - OPML

private struct BringYourShowsOPMLRow: View {
  @Bindable var model: PodcastSubscriptionOPMLModel
  @State private var isImporterPresented = false
  @State private var isPreviewPresented = false

  var body: some View {
    Button {
      model.resetImport()
      isImporterPresented = true
    } label: {
      BringYourShowsRowLabel(row: .importOPML)
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier(ScreenAccessibilityID.bringYourShowsImportOPML)
    .fileImporter(
      isPresented: $isImporterPresented,
      allowedContentTypes: OPMLFileSupport.allowedContentTypes
    ) { result in
      guard case .success(let url) = result else { return }
      Task {
        let data = (try? OPMLFileSupport.read(url)) ?? Data()
        await model.loadImport(data: data)
        isPreviewPresented = true
      }
    }
    .sheet(isPresented: $isPreviewPresented) {
      OPMLImportPreviewView(model: model)
        .adaptiveSheetPresentation(role: .large)
    }
  }
}

// MARK: - Restore

/// The same read → preview → confirm → restore flow as Settings › Podcasts › Backups, over the
/// same model and copy. It lives here rather than pulling the Backups form into onboarding.
private struct BringYourShowsRestoreRow: View {
  @Bindable var model: PodcastBackupRestoreModel
  let syncOn: Bool
  @State private var isImporterPresented = false

  var body: some View {
    Button {
      model.reset()
      isImporterPresented = true
    } label: {
      BringYourShowsRowLabel(row: .restoreBackup, isWorking: isBusy)
    }
    .buttonStyle(.plain)
    .disabled(isBusy)
    .accessibilityIdentifier(ScreenAccessibilityID.bringYourShowsRestoreBackup)
    .fileImporter(isPresented: $isImporterPresented, allowedContentTypes: [.json]) { result in
      guard case .success(let url) = result else { return }
      Task {
        // An unreadable or oversized file reads as empty, which the service reports as damaged.
        let data = (try? PodcastBackupFileSupport.read(url)) ?? Data()
        await model.read(data)
      }
    }
    .alert(
      alertTitle,
      isPresented: Binding(
        get: { alertTitle.isEmpty == false },
        set: { presented in if presented == false { dismissAlert() } })
    ) {
      alertActions
    } message: {
      Text(alertMessage)
    }
  }

  private var isBusy: Bool {
    switch model.phase {
    case .reading, .restoring: true
    case .idle, .preview, .finished, .failed: false
    }
  }

  /// Smart lists and listening history count as changes, so a file that differs only in them can
  /// still be merged.
  private func previewHasChanges(_ outcome: NativePodcastRestoreOutcome) -> Bool {
    PodcastBackupPresentation.hasChanges(outcome) || model.smartListsPending > 0
      || model.listeningDaysPending > 0
  }

  private var alertTitle: String {
    switch model.phase {
    case .preview(_, let outcome):
      previewHasChanges(outcome)
        ? PodcastBackupPresentation.previewTitle : PodcastBackupPresentation.nothingToRestoreTitle
    case .finished: PodcastBackupPresentation.finishedTitle
    case .failed: PodcastBackupPresentation.failedTitle
    case .idle, .reading, .restoring: ""
    }
  }

  private var alertMessage: String {
    switch model.phase {
    case .preview(let document, let outcome):
      previewHasChanges(outcome)
        ? "\(PodcastBackupPresentation.backupDate(document.exportedAt)) "
          + PodcastBackupPresentation.previewMessage(
            outcome, syncOn: syncOn, smartLists: model.smartListsPending,
            listeningDays: model.listeningDaysPending)
        : PodcastBackupPresentation.nothingToRestoreMessage
    case .finished(let outcome):
      PodcastBackupPresentation.finishedMessage(
        outcome, smartLists: model.smartListOutcome, smartListsFailed: model.smartListsFailed,
        listening: model.listeningOutcome, listeningFailed: model.listeningFailed)
    case .failed(let failure): PodcastBackupPresentation.failureMessage(failure)
    case .idle, .reading, .restoring: ""
    }
  }

  @ViewBuilder private var alertActions: some View {
    if case .preview(_, let outcome) = model.phase,
      previewHasChanges(outcome)
    {
      Button(PodcastDataSettingsCopy.consentCancel, role: .cancel) { model.reset() }
      Button(PodcastBackupPresentation.previewConfirm) {
        // Immediate, so the phase has left the preview before the alert re-reads its binding.
        Task.immediate { await model.confirm() }
      }
      .keyboardShortcut(.defaultAction)
    } else {
      Button("OK", role: .cancel) { model.reset() }
    }
  }

  /// The preview's own buttons decide it; resetting a preview here could race Merge Backup.
  private func dismissAlert() {
    switch model.phase {
    case .finished, .failed: model.reset()
    case .idle, .reading, .preview, .restoring: break
    }
  }
}

// MARK: - Host

private struct BringYourShowsHostModifier: ViewModifier {
  @Bindable var host: BringYourShowsHostModel
  let content: BringYourShowsContent?
  /// Nil until the followed-shows projection has loaded.
  let followedShowCount: Int?

  func body(content base: Content) -> some View {
    base
      .onAppear { host.onAppear(followedShowCount: followedShowCount) }
      .onChange(of: followedShowCount) { _, count in
        host.onAppear(followedShowCount: count)
      }
      .sheet(
        isPresented: $host.isPresented,
        onDismiss: { host.sheetDismissed() },
        content: {
          if let content {
            BringYourShowsSheet(
              content: content,
              onDismiss: { host.dismiss() },
              onAddPodcast: { host.dismiss(then: content.onAddPodcast) }
            )
            .adaptiveSheetPresentation(role: .fitted, compactDetents: [.large])
          }
        })
  }
}

extension View {
  /// Hosts Bring Your Shows. A nil `content` is the connected app, which never onboards.
  func bringYourShows(
    host: BringYourShowsHostModel, content: BringYourShowsContent?, followedShowCount: Int?
  ) -> some View {
    modifier(
      BringYourShowsHostModifier(
        host: host, content: content, followedShowCount: followedShowCount))
  }
}
