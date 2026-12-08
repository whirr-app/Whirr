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

  /// "Resume · 30 min", "Resume · 3 Chapters", "Resume · End of Book".
  static func resumeTitle(for choice: SleepTimerDuration, isEpisode: Bool) -> String {
    switch choice {
    case .off: return "Resume"
    case .fifteenMinutes: return "Resume · 15 min"
    case .thirtyMinutes: return "Resume · 30 min"
    case .fortyFiveMinutes: return "Resume · 45 min"
    case .sixtyMinutes: return "Resume · 60 min"
    case .custom(let seconds), .untilClockTime(let seconds):
      let minutes = Int((seconds / 60).rounded())
      return minutes > 0 ? "Resume · \(minutes) min" : "Resume"
    case .endOfChapter: return "Resume · End of Chapter"
    case .endOfChapters(let count):
      return count > 1 ? "Resume · \(count) Chapters" : "Resume · End of Chapter"
    case .endOfItem: return isEpisode ? "Resume · End of Episode" : "Resume · End of Book"
    }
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
        PlayerToastBanner(systemImage: "moon.zzz", message: "Sleep timer ended") {
          buttons(for: shown)
        }
        .transition(PlayerMotion.toastTransition(reduceMotion: reduceMotion))
      }
    }
    .animation(PlayerMotion.toastAnimation(reduceMotion: reduceMotion), value: shown)
    .task(id: ending) { await show(ending) }
  }

  private func buttons(for ending: SleepTimerEnding) -> some View {
    HStack(spacing: WhirrSpacing.xSmall) {
      Button(SleepTimerEndedPresentation.resumeTitle(for: ending.choice, isEpisode: isEpisode)) {
        start(ending.choice)
      }
      Button("+15 min") {
        start(.custom(seconds: SleepTimerEndedPresentation.extensionSeconds))
      }
      .accessibilityLabel("Play for 15 more minutes")
    }
    .buttonStyle(.bordered)
    .controlSize(.small)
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
