import AppModel
import DesignSystem
import Foundation

nonisolated extension PodcastShowViewPresentation {
  /// What a play pill's tap does.
  enum PlayPillTap: Equatable {
    /// The loaded episode: pause or resume it in place, as the row's swipe does.
    case toggleLoaded(pause: Bool)
    /// Begin a session. A finished episode begins again from its start: resuming its stored
    /// position would land at the end, as book detail's Play also avoids.
    case start(fromStart: Bool)

    /// Whether the tap prepares a session, which an episode unplayable offline cannot.
    var startsSession: Bool {
      if case .start = self { return true }
      return false
    }
  }

  struct PlayPill: Equatable {
    let state: PodcastEpisodePlayPillState
    let tap: PlayPillTap
  }

  static let playPillPlay = "Play"
  static let playPillResume = "Resume"
  static let playPillPause = "Pause"
  static let playPillPlayAgain = "Play again"

  /// The pill for one row. The look follows the episode's status, except that the episode now
  /// playing always shows Pause; the tap follows the player's control, except that a finished
  /// episode always starts again. `positionSeconds` is the row's list-cadence position, and
  /// `progressFraction` the listening state's own, so the bar cannot disagree with other rows.
  static func playPill(
    status: PodcastEpisodePlaybackStatus,
    control: PodcastEpisodeCardPlayControl,
    positionSeconds: Double,
    durationSeconds: Double?,
    progressFraction fraction: Double?
  ) -> PlayPill {
    let duration = durationSeconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    let remaining = duration.map { max($0 - positionSeconds, 0) }

    if control == .pause {
      return PlayPill(
        state: PodcastEpisodePlayPillState(
          glyph: .pause, text: remaining.map(DurationText.remaining) ?? playPillPause,
          progressFraction: fraction, widthClass: .inFlight, accessibilityLabel: playPillPause),
        tap: .toggleLoaded(pause: true))
    }
    switch status {
    case .played:
      return PlayPill(
        state: PodcastEpisodePlayPillState(
          glyph: .played, text: PodcastCopy.played, widthClass: .idle,
          accessibilityLabel: playPillPlayAgain),
        tap: .start(fromStart: true))
    case .inProgress:
      return PlayPill(
        state: PodcastEpisodePlayPillState(
          glyph: .play, text: remaining.map(DurationText.remaining) ?? playPillResume,
          progressFraction: fraction, widthClass: .inFlight,
          accessibilityLabel: spokenAction(
            playPillResume, remaining.map { "\(spokenDuration($0)) left" })),
        tap: control == .resume ? .toggleLoaded(pause: false) : .start(fromStart: false))
    case .unplayed:
      return PlayPill(
        state: PodcastEpisodePlayPillState(
          glyph: .play, text: duration.map(DurationText.short) ?? playPillPlay,
          widthClass: .idle,
          accessibilityLabel: spokenAction(playPillPlay, duration.map { spokenDuration($0, isLength: true) })),
        tap: control == .resume ? .toggleLoaded(pause: false) : .start(fromStart: false))
    }
  }

  private static func spokenAction(_ verb: String, _ detail: String?) -> String {
    detail.map { "\(verb), \($0)" } ?? verb
  }

  /// "1 hour 17 minutes", "45 minutes", "2 hours", "less than a minute": the pill's printed
  /// figure in words, on the same minute rounding as `DurationText.compact`.
  static func spokenDuration(_ seconds: Double, isLength: Bool = false) -> String {
    // An episode length uses the row’s whole minutes. Remaining time follows the rounded player clock.
    if isLength && seconds > 0 && seconds < 60 { return "1 minute" }
    guard seconds.isFinite, seconds >= 60 else { return "less than a minute" }
    let totalMinutes = Int((min(seconds, 1e9) / 60).rounded(isLength ? .down : .toNearestOrAwayFromZero))
    let hours = totalMinutes / 60
    let minutes = totalMinutes % 60
    let hourText = hours == 1 ? "1 hour" : "\(hours) hours"
    let minuteText = minutes == 1 ? "1 minute" : "\(minutes) minutes"
    if hours == 0 { return minuteText }
    if minutes == 0 { return hourText }
    return "\(hourText) \(minuteText)"
  }
}
