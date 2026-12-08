import AppModel
import SwiftUI

/// A detail page's one line for a title that can't play offline: the same rule and copy as a
/// dimmed browse card, for the screen whose Play the offline gate would refuse.
struct UnavailableOfflineLine: View {
  let title: OfflineTitle

  @Environment(\.offlineAvailability) private var offlineAvailability

  var body: some View {
    if let text = Self.text(title, offlineAvailability) {
      Label(text, systemImage: "icloud.slash")
        .font(.footnote)
        .foregroundStyle(.secondary)
    }
  }

  static func text(_ title: OfflineTitle, _ availability: OfflineAvailability?) -> String? {
    availability.isUnplayable(title) ? ItemDownloadCopy.unavailableOffline : nil
  }
}
