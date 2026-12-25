import ABSApi
import DesignSystem
import SwiftUI

/// Apple Watch in podcasts-only Settings (ADR 0022). With no Audiobookshelf account there is
/// nothing to set up: the Watch plays the episodes this phone sends, so the screen says whether
/// the Watch app can take them and manages what is on it.
struct WatchPodcastsOnlyView: View {
  var model: WatchPhoneSetupModel
  var coverClient: (any ArtworkServing)? = nil
  @Environment(\.watchCopies) private var watchCopies

  var body: some View {
    Form {
      Section {
        Text(
          WatchPodcastsOnlyPresentation.status(
            installGuidance: model.installGuidance,
            readiness: watchCopies?.watchAppReadiness ?? .unknown)
        )
        .accessibilityIdentifier("watchPodcastsOnly.status")
      } footer: {
        Text(WatchPodcastsOnlyPresentation.footer)
      }
      WatchEpisodeCopiesSection(coverClient: coverClient)
    }
    .navigationTitle("Apple Watch")
    .navigationBarTitleDisplayMode(.inline)
    .task { model.refreshInstallState() }
  }
}

/// The podcasts-only Watch screen's copy, kept apart from the view so a test can pin it.
nonisolated enum WatchPodcastsOnlyPresentation {
  static let rowDetail = "Episodes you send to your Watch"
  static let footer = """
    Send an episode from its menu or the player. It downloads to your Watch and plays there \
    without your iPhone.
    """

  /// The install state comes first: an unpaired Watch or a missing app is the one thing to fix.
  /// Otherwise the Watch app's own last report says whether it can fetch what this phone sends.
  static func status(installGuidance: String?, readiness: WatchAppReadiness) -> String {
    if let installGuidance { return installGuidance }
    switch readiness {
    case .canFetch: return "Whirr on your Watch is ready for episodes."
    case .needsUpdate: return "Update Whirr on your Watch to receive episodes."
    case .unknown: return "Open Whirr on your Watch once so it can receive episodes."
    case .notInstalled: return "Whirr isn’t on your Watch."
    }
  }
}
