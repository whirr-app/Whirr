import DesignSystem
import PlayerCore
import SwiftUI

/// What the ended strip says and how long it stays. Pure, so it is pinned without a view.
enum SleepTimerEndedPresentation {
  /// How long the strip and the Lock Screen's ended activity stay when the restart window is Off.
  static let offWindowSeconds: Double = 300
  /// The strip's second button; the one extension amount every surface uses.
  static let extensionSeconds = ExtendSleepTimerIntent.extensionSeconds

  /// The restart window, so the offer lasts exactly as long as pressing play would restart the
  /// timer anyway; five minutes when the window is Off.
  static func windowSeconds(graceSeconds: Double) -> Double {
    graceSeconds > 0 ? graceSeconds : offWindowSeconds
  }

  /// Seconds the offer has left, or nil once it has lapsed. Both times are
  /// `PlaybackClock.continuousNow()` readings, so time the phone spent asleep counts.
  static func secondsLeft(of ending: SleepTimerEnding, continuousNow: Double, window: Double) -> Double? {
    let left = ending.endedAt + window - continuousNow
    return left > 0 ? left : nil
  }

  /// The timer Resume starts again, shown under the strip's title: "30 min", "3 Chapters",
  /// "End of Book". Nil when there is no timer to name. Off the button, so it stays one word and
  /// the strip one row.
  static func timerDetail(for choice: SleepTimerDuration, isEpisode: Bool) -> String? {
    switch choice {
    case .off: return nil
    case .fifteenMinutes: return "15 min"
    case .thirtyMinutes: return "30 min"
    case .fortyFiveMinutes: return "45 min"
    case .sixtyMinutes: return "60 min"
    case .custom(let seconds), .untilClockTime(let seconds):
      let minutes = Int((seconds / 60).rounded())
      return minutes > 0 ? "\(minutes) min" : nil
    case .endOfChapter: return "End of Chapter"
    case .endOfChapters(let count):
      return count > 1 ? "\(count) Chapters" : "End of Chapter"
    case .endOfItem: return isEpisode ? "End of Episode" : "End of Book"
    }
  }

  static func resumeAccessibilityLabel(for choice: SleepTimerDuration, isEpisode: Bool) -> String {
    timerDetail(for: choice, isEpisode: isEpisode).map { "Resume, sleep timer \($0)" } ?? "Resume"
  }
}

/// Over the bottom of the expanded player after a sleep timer stopped playback: Resume with the
/// same timer, or play on for 15 minutes. Gone when the restart window lapses, or as soon as
/// playback resumes or a timer is chosen by any route, since the player clears its ending then.
struct SleepTimerEndedStrip: View {
  let player: any PlaybackControlling
  let isEpisode: Bool
  /// Starts playback the way the player's own play button does.
  let play: () -> Void
  var continuousNow: () -> Double = { SystemPlaybackClock().continuousNow() }
  var graceSeconds: () -> Double = { UserDefaultsPlaybackPreferences().loadSleepTimerResumeGraceSeconds() }

  @State private var shown: SleepTimerEnding?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let ending = player.sleepTimerEnding
    ZStack {
      if let shown {
        PlayerToastBanner(
          systemImage: "moon.zzz", message: "Sleep timer ended",
          detail: SleepTimerEndedPresentation.timerDetail(for: shown.choice, isEpisode: isEpisode)
        ) {
          buttons(for: shown)
        }
        .transition(PlayerMotion.toastTransition(reduceMotion: reduceMotion))
      }
    }
    .animation(PlayerMotion.toastAnimation(reduceMotion: reduceMotion), value: shown)
    .task(id: ending) { await show(ending) }
  }

  /// Plain text actions in the primary ink, like every other toast's. The strip sits in an overlay
  /// outside the page's neutral tint, so it sets its own.
  private func buttons(for ending: SleepTimerEnding) -> some View {
    HStack(spacing: WhirrSpacing.small) {
      Button("Resume") {
        start(ending.choice)
      }
      .fontWeight(.semibold)
      .accessibilityLabel(
        SleepTimerEndedPresentation.resumeAccessibilityLabel(for: ending.choice, isEpisode: isEpisode))
      Button("+15 min") {
        start(.custom(seconds: SleepTimerEndedPresentation.extensionSeconds))
      }
      .foregroundStyle(.secondary)
      .accessibilityLabel("Play for 15 more minutes")
    }
    .buttonStyle(.borderless)
    .tint(.primary)
    .frame(minHeight: WhirrMetric.minimumTouchTarget)
    .fixedSize()
  }

  /// The timer first, so the resume finds one running and the restart window leaves it alone.
  private func start(_ timer: SleepTimerDuration) {
    player.send(.setSleepTimer(timer))
    play()
  }

  private func show(_ ending: SleepTimerEnding?) async {
    guard let ending,
      let left = SleepTimerEndedPresentation.secondsLeft(
        of: ending, continuousNow: continuousNow(),
        window: SleepTimerEndedPresentation.windowSeconds(graceSeconds: graceSeconds()))
    else {
      shown = nil
      return
    }
    shown = ending
    try? await Task.sleep(for: .seconds(left))
    guard Task.isCancelled == false else { return }
    shown = nil
  }
}
