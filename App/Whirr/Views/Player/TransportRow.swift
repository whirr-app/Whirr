import AppModel
import DesignSystem
import SwiftUI

/// The transport observes playback intent and the next skip action independently of position ticks.
struct TransportRow: View {
  let playback: PlaybackModel
  let itemID: String
  let episodeID: String?
  let isEnabled: Bool
  let seekFeedback: SeekFeedbackState
  /// The page's ink, filling the play/pause disc like the item-detail Resume button; artwork colour
  /// is the ground behind the controls, never a tint on one. Resolved by the page (which owns the
  /// palette store) so this leaf redraws only on the playback intent.
  let playPauseFill: Color

  @AppStorage(SkipIntervalConfiguration.forwardStorageKey)
  private var storedForwardSkipSeconds = SkipIntervalConfiguration.defaultForwardSeconds
  @AppStorage(SkipIntervalConfiguration.backwardStorageKey)
  private var storedBackwardSkipSeconds = SkipIntervalConfiguration.defaultBackwardSeconds
  /// Tap counters, so only the listener's own taps are felt: see `ControlHaptics`.
  @State private var playPauseTaps = 0
  @State private var skipTaps = 0
  @Environment(\.listenOfferStarts) private var listenOfferStarts

  var body: some View {
    let intended = playback.isPlaybackIntended(for: itemID)
    let forwardSkipSeconds = SkipIntervalConfiguration.resolvedSeconds(
      storedForwardSkipSeconds, forward: true)
    let forwardButton = SkipIntervalConfiguration.forwardButton(
      seconds: forwardSkipSeconds,
      skipsAd: playback.skipsAd(
        itemID: itemID, episodeID: episodeID, forwardSeconds: forwardSkipSeconds))
    let backwardSkipSeconds = SkipIntervalConfiguration.resolvedSeconds(
      storedBackwardSkipSeconds, forward: false)
    let intents = PlayerTransportIntents(
      playback: playback, itemID: itemID, episodeID: episodeID, seekFeedback: seekFeedback,
      offers: listenOfferStarts)
    return TransportControlsView(
      isPlaying: intended,
      playPauseAccessibilityLabel: intended ? "Pause" : "Play",
      playPauseSystemImage: intended ? "pause.fill" : "play.fill",
      skipBackAccessibilityLabel: SkipIntervalConfiguration.accessibilityLabel(
        seconds: backwardSkipSeconds, forward: false),
      skipBackAccessibilityHint: SkipIntervalConfiguration.accessibilityHint(
        seconds: backwardSkipSeconds, forward: false),
      skipBackSystemImage: SkipIntervalConfiguration.systemImage(
        seconds: backwardSkipSeconds, forward: false),
      skipForwardAccessibilityLabel: forwardButton.label,
      skipForwardAccessibilityHint: forwardButton.hint,
      skipForwardSystemImage: forwardButton.image,
      skipForwardBadge: forwardButton.badge,
      onPlayPauseTap: {
        playPauseTaps &+= 1
        intents.toggle()
      },
      onSkipBackTap: {
        skipTaps &+= 1
        intents.skip(by: -Double(backwardSkipSeconds))
      },
      onSkipForwardTap: {
        skipTaps &+= 1
        intents.skip(by: Double(forwardSkipSeconds))
      },
      playPauseFill: playPauseFill
    )
    .disabled(isEnabled == false)
    .sensoryFeedback(ControlHaptics.transport, trigger: playPauseTaps)
    .sensoryFeedback(ControlHaptics.skip, trigger: skipTaps)
    .accessibilityIdentifier(PlayerAccessibilityID.expandedTransportControls)
  }
}
