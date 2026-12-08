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

  @Test("Resume names the timer it starts again")
  func resumeTitles() {
    let cases: [(SleepTimerDuration, Bool, String)] = [
      (.thirtyMinutes, false, "Resume · 30 min"),
      (.custom(seconds: 1_200), false, "Resume · 20 min"),
      (.untilClockTime(secondsFromNow: 2_700), false, "Resume · 45 min"),
      (.endOfChapter, false, "Resume · End of Chapter"),
      (.endOfChapters(count: 3), false, "Resume · 3 Chapters"),
      (.endOfItem, true, "Resume · End of Episode"),
      (.endOfItem, false, "Resume · End of Book"),
    ]
    for (choice, isEpisode, title) in cases {
      #expect(SleepTimerEndedPresentation.resumeTitle(for: choice, isEpisode: isEpisode) == title)
    }
  }

  @Test("+15 min is the one extension amount")
  func extensionAmount() {
    #expect(SleepTimerEndedPresentation.extensionSeconds == ExtendSleepTimerIntent.extensionSeconds)
  }
}
