import SwiftUI
import WatchPlayback
import WatchProtocol

struct WatchAccountView: View {
  @Environment(WatchLibraryModel.self) private var model
  @State private var confirmingDisconnect = false
  @State private var orphanedBytes: Int64 = 0
  @State private var confirmingRemoval = false
  var body: some View {
    List {
      if let account = model.account {
        Label("Connected", systemImage: "checkmark.circle.fill")
        Text(account.username ?? "Audiobookshelf")
        Button("Disconnect Watch", role: .destructive) { confirmingDisconnect = true }
          .frame(minHeight: 44).disabled(model.busy)
          .confirmationDialog(
            "Disconnect this Watch? Audiobookshelf downloads on the Watch will be removed.",
            isPresented: $confirmingDisconnect, titleVisibility: .visible
          ) {
            Button("Disconnect", role: .destructive) { Task { await model.logout() } }
            Button("Cancel", role: .cancel) {}
          }
      } else {
        Text(signedOutText).font(.caption).foregroundStyle(.secondary)
        if model.busy { ProgressView("Connecting") }
        if orphanedBytes > 0 { orphanedDownloadsButton }
      }
      WatchActionStatusView(observesPhoneCommands: false)
    }.navigationTitle("Settings")
      .task(id: model.account == nil) { orphanedBytes = model.session.orphanedDownloadBytes }
  }

  private var orphanedDownloadsButton: some View {
    Button("Remove Audiobookshelf Downloads", role: .destructive) { confirmingRemoval = true }
      .frame(minHeight: 44).disabled(model.busy)
      .confirmationDialog(
        "Remove \(orphanedBytes.formatted(.byteCount(style: .file))) of Audiobookshelf downloads? "
          + "Download them again after you reconnect.",
        isPresented: $confirmingRemoval, titleVisibility: .visible
      ) {
        Button("Remove", role: .destructive) {
          model.session.removeOrphanedDownloads()
          orphanedBytes = model.session.orphanedDownloadBytes
        }
        Button("Cancel", role: .cancel) {}
      }
  }

  private var signedOutText: String {
    model.isPodcastsOnly
      ? "Send episodes from Whirr on your iPhone. They play here without your iPhone."
      : "On your iPhone, open Whirr → Settings → Apple Watch."
  }
}
