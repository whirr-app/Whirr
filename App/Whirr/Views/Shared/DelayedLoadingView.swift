import DesignSystem
import SwiftUI

/// A screen's loading state, blank until the load outlasts `RootPresentationMotion.loadingPlaceholderDelay`,
/// so one that settles sooner shows no indicator at all. Build it only in the loading branch: the
/// wait belongs to the view's identity, and leaving the branch cancels it.
///
/// The indicator is laid out from the start, only unseen, so a sheet sized by its content does not
/// open collapsed and then grow.
struct DelayedLoadingView: View {
  let message: String
  @State private var hasWaited = false

  var body: some View {
    LoadingStateView(message: message)
      .opacity(hasWaited ? 1 : 0)
      .accessibilityHidden(!hasWaited)
      .task {
        guard (try? await Task.sleep(for: RootPresentationMotion.loadingPlaceholderDelay)) != nil else { return }
        hasWaited = true
        // The indicator appears without moving focus, so VoiceOver hears of it only from this.
        AccessibilityNotification.Announcement(message).post()
      }
  }
}
