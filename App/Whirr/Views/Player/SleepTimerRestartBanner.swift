import DesignSystem
import PlayerCore
import SwiftUI

/// What the restart banner says. Pure, so the wording is pinned without a view.
enum SleepTimerRestartPresentation {
  static let displayDuration: Double = 3

  /// The countdown's length when it has one, so the listener knows how long they have. Timers
  /// pinned to a boundary say only that the timer is back: end of chapter and end of item reduce
  /// to the same mode, and naming the wrong one would be worse than naming neither.
  static func message(for timer: SleepTimerState) -> String {
    guard case .countdown = timer.mode, let seconds = timer.configuredSeconds, seconds >= 60 else {
      return "Sleep timer restarted"
    }
    return "Sleep timer restarted for \(Int(seconds / 60)) min"
  }
}

/// A brief note over the bottom of the expanded player when a resume brings the sleep timer back.
/// Drawn above the bookmark confirmation in one stack (`playerBookmarkConfirmation`), so the two
/// never overlap when a resume and a save land together.
/// It reacts to the change rather than the value, so opening the player later does not replay a
/// notice about something that already happened. A leaf of its own because it reads the live
/// timer, which ticks every second while a countdown runs.
struct SleepTimerRestartBanner: View {
  let player: any PlaybackControlling

  @State private var message: String?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let timer = player.quickActionsSleepTimer
    ZStack {
      if let message {
        PlayerToastBanner(systemImage: "moon.zzz", message: message)
          .transition(PlayerMotion.toastTransition(reduceMotion: reduceMotion))
      }
    }
    .animation(PlayerMotion.toastAnimation(reduceMotion: reduceMotion), value: message)
    .allowsHitTesting(false)
    .onChange(of: timer.restartedOnResume) { _, restarted in
      message = restarted ? SleepTimerRestartPresentation.message(for: timer) : nil
    }
    .sensoryFeedback(trigger: message) { _, new in new == nil ? nil : .success }
    .task(id: message) {
      guard let message else { return }
      AccessibilityNotification.Announcement(message).post()
      try? await Task.sleep(for: .seconds(SleepTimerRestartPresentation.displayDuration))
      guard Task.isCancelled == false else { return }
      self.message = nil
    }
  }
}
