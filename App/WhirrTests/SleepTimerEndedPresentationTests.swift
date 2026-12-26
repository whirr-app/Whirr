import PlayerCore
import Testing

@testable import Whirr

/// The expanded player's strip after a sleep timer stopped playback.
@Suite("Sleep timer ended strip")
struct SleepTimerEndedPresentationTests {
  @Test("the strip stays for the restart window, or five minutes when that is off")
  func window() {
    #expect(SleepTimerEndedPresentation.windowSeconds(graceSeconds: 600) == 600)
    #expect(SleepTimerEndedPresentation.windowSeconds(graceSeconds: 0) == 300)
    let ending = SleepTimerEnding(choice: .thirtyMinutes, endedAt: 1_000)
    #expect(SleepTimerEndedPresentation.secondsLeft(of: ending, continuousNow: 1_100, window: 300) == 200)
    #expect(SleepTimerEndedPresentation.secondsLeft(of: ending, continuousNow: 1_300, window: 300) == nil)
  }

  @Test("the detail line names the timer Resume starts again, so the button stays one word")
  func timerDetails() {
    let cases: [(SleepTimerDuration, Bool, String?)] = [
      (.off, false, nil),
      (.thirtyMinutes, false, "30 min"),
      (.custom(seconds: 1_200), false, "20 min"),
      (.custom(seconds: 10), false, nil),
      (.untilClockTime(secondsFromNow: 2_700), false, "45 min"),
      (.endOfChapter, false, "End of Chapter"),
      (.endOfChapters(count: 1), false, "End of Chapter"),
      (.endOfChapters(count: 3), false, "3 Chapters"),
      (.endOfItem, true, "End of Episode"),
      (.endOfItem, false, "End of Book"),
    ]
    for (choice, isEpisode, detail) in cases {
      #expect(SleepTimerEndedPresentation.timerDetail(for: choice, isEpisode: isEpisode) == detail)
    }
  }

  @Test("VoiceOver hears which timer Resume starts")
  func resumeAccessibilityLabel() {
    let label = SleepTimerEndedPresentation.resumeAccessibilityLabel(
      for: .endOfChapters(count: 2), isEpisode: false)
    #expect(label == "Resume, sleep timer 2 Chapters")
    #expect(SleepTimerEndedPresentation.resumeAccessibilityLabel(for: .off, isEpisode: false) == "Resume")
  }

  @Test("+15 min is the one extension amount")
  func extensionAmount() {
    #expect(SleepTimerEndedPresentation.extensionSeconds == ExtendSleepTimerIntent.extensionSeconds)
  }
}
