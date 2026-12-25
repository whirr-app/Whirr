import ABSApi
import DesignSystem
import SwiftUI

/// On Apple Watch and the Remove Played switch, shared by the connected Watch screen and the
/// podcasts-only one: received copies belong to the Watch install, not an account (ADR 0022), so
/// both modes manage them the same way. Draws nothing when the shell injects no Watch copies.
struct WatchEpisodeCopiesSection: View {
  /// The shell's shared artwork pipeline, passed to On Apple Watch.
  var coverClient: (any ArtworkServing)?
  @Environment(\.watchCopies) private var watchCopies
  /// Default on, so an install that never opens this screen keeps the documented behaviour.
  @AppStorage(WatchEpisodeSendPreferences.removesPlayedEpisodesKey)
  private var removesPlayedEpisodes = true

  var body: some View {
    if let watchCopies {
      Section {
        NavigationLink {
          OnAppleWatchView(coverClient: coverClient)
        } label: {
          Label(OnAppleWatchPresentation.title, systemImage: "applewatch")
        }
        .accessibilityIdentifier("watchSetup.onAppleWatch")

        Toggle(OnAppleWatchPresentation.removePlayedTitle, isOn: $removesPlayedEpisodes)
          // The app tint is near-white in dark appearance, so an untinted switch draws white on
          // white here. Every other Settings toggle names the brand navy.
          .tint(AppChrome.brandTint)
          .onChange(of: removesPlayedEpisodes) { _, _ in
            // Plans both desired sets: followed-show episodes and Audiobookshelf titles.
            WatchCompanionRuntime.shared.refreshEpisodeSend()
          }
          .accessibilityIdentifier("watchSetup.removePlayed")
      } header: {
        Text(OnAppleWatchPresentation.title)
      } footer: {
        Text(OnAppleWatchPresentation.removePlayedFooter)
      }
      .task {
        watchCopies.start()
        watchCopies.refreshWatchAvailability()
      }
    }
  }
}
