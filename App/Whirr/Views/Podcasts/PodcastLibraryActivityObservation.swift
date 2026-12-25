import Persistence
import SwiftUI

/// Followed shows' full unplayed and in-progress counts, read only while a List draws them: the
/// query counts every followed show's whole feed, so a grid, which shows none of it, reads nothing.
/// The last counts stay while inactive, so a return to List starts from them, not from nothing.
struct PodcastLibraryActivityObservation: ViewModifier {
  @Binding var counts: [String: NativePodcastShowsSnapshot.Activity]?
  let reader: (any NativePodcastShowsReading)?
  let isActive: Bool

  func body(content: Content) -> some View {
    content.task(id: isActive) {
      guard isActive, let reader else { return }
      for await value in reader.observeLibraryActivity() {
        // A cancelled task's late value belongs to a surface that has left List.
        guard !Task.isCancelled else { return }
        if counts != value { counts = value }
      }
    }
  }
}
