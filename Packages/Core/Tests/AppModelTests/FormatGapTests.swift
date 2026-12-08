import Testing

@testable import AppModel

/// Naming how far one format is ahead.
@Suite struct FormatGapTests {
  @Test func unknownInputsNameNothing() {
    #expect(FormatGap.seconds(ahead: nil, behind: 0.1, duration: 3_600) == nil)
    #expect(FormatGap.seconds(ahead: 0.5, behind: nil, duration: 3_600) == nil)
    #expect(FormatGap.seconds(ahead: 0.5, behind: 0.1, duration: nil) == nil)
    #expect(FormatGap.seconds(ahead: 0.5, behind: 0.1, duration: 0) == nil)
  }

  @Test func underTwoMinutesOrBehindNamesNothing() {
    #expect(FormatGap.seconds(ahead: 0.51, behind: 0.5, duration: 3_600) == nil)
    #expect(FormatGap.seconds(ahead: 0.5, behind: 0.51, duration: 36_000) == nil)
    #expect(abs((FormatGap.seconds(ahead: 0.6, behind: 0.5, duration: 3_600) ?? 0) - 360) < 0.01)
  }

  /// The gap is the listener's own time, but whether to name it is the audio's.
  @Test func aSpeedNamesTheListeningTimeAtThatSpeed() {
    #expect(abs((FormatGap.seconds(ahead: 0.6, behind: 0.5, duration: 3_600, rate: 1.5) ?? 0) - 240) < 0.01)
    #expect(abs((FormatGap.seconds(ahead: 0.54, behind: 0.5, duration: 3_600, rate: 2) ?? 0) - 72) < 0.01)
    #expect(FormatGap.seconds(ahead: 0.51, behind: 0.5, duration: 3_600, rate: 0.5) == nil)
    #expect(abs((FormatGap.seconds(ahead: 0.6, behind: 0.5, duration: 3_600, rate: 0) ?? 0) - 360) < 0.01)
  }

  @Test func belowTheHourRoundsToFiveMinutesAtLeastFive() {
    #expect(FormatGap.phrase(120) == "about 5 min")
    #expect(FormatGap.phrase(7 * 60) == "about 5 min")
    #expect(FormatGap.phrase(18 * 60) == "about 20 min")
    #expect(FormatGap.phrase(57 * 60) == "about 55 min")
  }

  @Test func fromFiftySevenAndAHalfMinutesRoundsToTheQuarterHour() {
    #expect(FormatGap.phrase(57.5 * 60) == "about 1 hr")
    #expect(FormatGap.phrase(80 * 60) == "about 1 hr 15 min")
    #expect(FormatGap.phrase(100 * 60) == "about 1 hr 45 min")
    #expect(FormatGap.phrase(5 * 3_600) == "about 5 hr")
  }
}
