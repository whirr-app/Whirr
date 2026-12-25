#if DEBUG || PERF_INVESTIGATION
  import AppModel
  import SwiftUI

  struct SkipFlagButton: View {
    let playback: PlaybackModel
    let item: String
    let episode: String
    @State private var message: String?
    @State private var saving = false
    @State private var reset: Task<Void, Never>?

    var body: some View {
      Button {
        guard !saving else { return }
        reset?.cancel()
        guard let report = SkipFlag.capture(playback, item: item, episode: episode) else {
          feedback("Try again")
          return
        }
        saving = true
        Task {
          do {
            try await SkipFlagStore.shared.record(report)
            feedback("Flag saved")
          } catch { feedback("Save failed") }
          saving = false
        }
      } label: {
        Label(message ?? "Flag bad skip", systemImage: message == "Flag saved" ? "checkmark" : "flag.fill")
          .font(.subheadline.bold()).foregroundStyle(.white)
          .padding(.horizontal, 12).frame(minHeight: 44)
          .background(.black.opacity(0.82), in: Capsule())
      }.buttonStyle(.plain)
        .disabled(saving)
        .accessibilityHint("Saves a local playback report without changing playback.")
        .padding(8)
    }

    private func feedback(_ text: String) {
      message = text
      reset = Task {
        try? await Task.sleep(for: .seconds(2))
        if !Task.isCancelled { message = nil }
      }
    }
  }
#endif
