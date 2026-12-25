import AppModel
import DesignSystem
import SwiftUI
import SyncEngine

/// "On this network": the setup screen's local sweep. It searches as it appears, stops when it
/// goes, and hands a chosen server back to setup as if its address had been typed.
struct ServerScanSheet: View {
  @Bindable var model: ServerScanModel
  /// Called with the chosen server; the presenter fills the field, dismisses and continues.
  let onChoose: (DiscoveredServer) -> Void

  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List {
        portSection
        stateContent
      }
      .navigationTitle(ServerScanCopy.sheetTitle)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(ServerScanCopy.cancel) { dismiss() }
            // Chrome stays neutral: setup tints its whole tree with the brand accent.
            .tint(.primary)
            .accessibilityIdentifier("serverScan.cancel")
        }
      }
    }
    .onAppear { model.start() }
    .onDisappear { model.stop() }
  }

  private var portSection: some View {
    Section {
      LabeledContent(ServerScanCopy.portLabel) {
        TextField(String(ServerScanModel.defaultPort), text: $model.portText)
          .keyboardType(.numberPad)
          .multilineTextAlignment(.trailing)
          .monospacedDigit()
          .accessibilityLabel(ServerScanCopy.portLabel)
          .accessibilityIdentifier("serverScan.port")
      }
    }
  }

  @ViewBuilder
  private var stateContent: some View {
    switch model.copy {
    case .results(let footer):
      resultsSection(footer: footer)
    case .nothingFound(let title, let body, let hint):
      messageSection(title: title, lines: [body, hint], showsSearch: true)
    case .noWiFi(let title, let body):
      messageSection(title: title, lines: [body], showsSearch: false)
    }
  }

  private func resultsSection(footer: String?) -> some View {
    Section {
      ForEach(model.rows) { row in
        Button {
          onChoose(row.server)
        } label: {
          ServerScanRow(row: row)
        }
        .accessibilityIdentifier("serverScan.row")
      }
      if let footer {
        HStack(spacing: WhirrSpacing.small) {
          ProgressView()
          Text(footer)
            .font(.subheadline)
            .foregroundStyle(WhirrColorToken.textSecondary.color)
          Spacer(minLength: WhirrSpacing.small)
          Button(ServerScanCopy.stop) { model.stop() }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("serverScan.stop")
        }
      } else if model.port != model.scannedPort {
        // The port changed after a sweep that found something: offer the same search the empty
        // state does, without a second prominent button on a list.
        Button(ServerScanCopy.searchPort(model.port)) { model.start() }
          .disabled(model.port == nil)
          .accessibilityIdentifier("serverScan.search")
      }
    }
  }

  private func messageSection(title: String, lines: [String], showsSearch: Bool) -> some View {
    Section {
      VStack(spacing: WhirrSpacing.small) {
        Text(title)
          .font(.headline)
          .multilineTextAlignment(.center)
        ForEach(lines, id: \.self) { line in
          Text(line)
            .font(.subheadline)
            .foregroundStyle(WhirrColorToken.textSecondary.color)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        if showsSearch {
          Button {
            model.start()
          } label: {
            Text(ServerScanCopy.searchPort(model.port))
              .font(.headline)
              .frame(maxWidth: .infinity, minHeight: WhirrMetric.minimumTouchTarget)
          }
          .appPrimaryCapsule()
          .disabled(model.port == nil)
          .padding(.top, WhirrSpacing.xSmall)
          .accessibilityIdentifier("serverScan.search")
        }
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, WhirrSpacing.small)
    }
  }
}

/// One found server: its name (or IP), then IP and version, and a warning when it cannot be used
/// as it is.
private struct ServerScanRow: View {
  let row: ServerScanModel.Row

  var body: some View {
    VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
      Text(row.title)
        .font(.body.weight(.medium))
        .foregroundStyle(WhirrColorToken.textPrimary.color)
      Text(row.detail)
        .font(.subheadline.monospacedDigit())
        .foregroundStyle(WhirrColorToken.textSecondary.color)
      if let caveat {
        Label(caveat, systemImage: "exclamationmark.triangle.fill")
          .font(.footnote.weight(.medium))
          .foregroundStyle(WhirrColorToken.errorText.color)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }

  private var caveat: String? {
    if row.needsUpdate { return ServerScanCopy.needsUpdate }
    if row.server.isInitialized == false { return ServerScanCopy.notSetUp }
    return nil
  }
}
