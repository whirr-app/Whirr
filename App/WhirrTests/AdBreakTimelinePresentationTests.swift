import AppModel
import DesignSystem
import Testing

@testable import Whirr

/// The expanded player's ad-break segments, centre line and VoiceOver clause, against the agreed
/// mock's 58:20 episode.
@Suite("Ad-break timeline presentation")
struct AdBreakTimelinePresentationTests {
  typealias Presentation = AdBreakTimelinePresentation

  static let duration = 3_500.0
  static let breaks = AdSkipBreaks(breaks: [
    .init(start: 0, end: 65, endsItem: false),
    .init(start: 1_120, end: 1_252, endsItem: false),
    .init(start: 2_290, end: 2_425, endsItem: false),
    .init(start: 3_390, end: 3_500, endsItem: true),
  ])

  private func situation(
    at time: Double, scrubbing: Bool = false, scope: ClosedRange<Double> = 0...duration
  ) -> Presentation.Situation? {
    Presentation.situation(
      breaks: Self.breaks, time: time, isScrubbing: scrubbing, scopeStart: scope.lowerBound,
      scopeEnd: scope.upperBound)
  }

  private func line(at time: Double, scrubbing: Bool = false) -> Presentation.Line? {
    situation(at: time, scrubbing: scrubbing).map(Presentation.line(for:))
  }

  // MARK: - Marks

  @Test("each break maps to its fraction of a whole-episode bar")
  func marksSpanTheEpisode() {
    let marks = Presentation.marks(breaks: Self.breaks, scopeStart: 0, scopeEnd: Self.duration)
    #expect(marks.count == 4)
    #expect(marks[0] == PlaybackScrubber.Mark(start: 0, end: 65 / Self.duration))
    #expect(marks[3] == PlaybackScrubber.Mark(start: 3_390 / Self.duration, end: 1))
  }

  @Test("a chapter's bar shows only its breaks, clipped to its edges")
  func marksClipToTheScope() {
    let marks = Presentation.marks(breaks: Self.breaks, scopeStart: 1_200, scopeEnd: 2_300)
    #expect(marks.count == 2)
    #expect(marks[0].start == 0)
    #expect(abs(marks[0].end - 52.0 / 1_100) < 1e-9)
    #expect(abs(marks[1].start - 1_090.0 / 1_100) < 1e-9)
    #expect(marks[1].end == 1)
  }

  @Test("no breaks or an unusable scope draws no marks")
  func noMarksWithoutBreaksOrScope() {
    #expect(Presentation.marks(breaks: nil, scopeStart: 0, scopeEnd: Self.duration).isEmpty)
    #expect(Presentation.marks(breaks: Self.breaks, scopeStart: 0, scopeEnd: 0).isEmpty)
    #expect(Presentation.marks(breaks: Self.breaks, scopeStart: 0, scopeEnd: .nan).isEmpty)
  }

  // MARK: - Centre line

  @Test("a scrub inside a break says letting go plays it, including at its exact start")
  func scrubbingInsideABreak() {
    #expect(situation(at: 1_150, scrubbing: true) == .scrubbingInBreak)
    #expect(situation(at: 1_120, scrubbing: true) == .scrubbingInBreak)
    #expect(
      line(at: 1_150, scrubbing: true)
        == .init(full: "Ad break · plays if you let go here", short: "Plays if you let go"))
    #expect(situation(at: 1_000, scrubbing: true) == nil)
  }

  @Test("inside a break the line counts down to its end, in the clocks' own format")
  func insideABreak() {
    #expect(situation(at: 1_180) == .inBreak(secondsLeft: 72))
    #expect(
      line(at: 1_180) == .init(full: "In an ad break · 01:12 left", short: "Ad break · 01:12 left"))
    #expect(line(at: 1_179.5)?.full == "In an ad break · 01:13 left")
  }

  @Test("upcoming breaks stay silent, including closing ads and exact starts")
  func noAdvanceNotice() {
    for time in [0.0, 280, 1_119, 1_120, 1_252, 2_500, 3_390] {
      #expect(situation(at: time) == nil)
    }
  }

  @Test("past the last break there is nothing to say")
  func nothingAfterTheLastBreak() {
    let early = AdSkipBreaks(breaks: [.init(start: 100, end: 200, endsItem: false)])
    #expect(
      Presentation.situation(
        breaks: early, time: 300, isScrubbing: false, scopeStart: 0, scopeEnd: Self.duration) == nil)
    #expect(
      Presentation.situation(
        breaks: nil, time: 300, isScrubbing: false, scopeStart: 0, scopeEnd: Self.duration) == nil)
  }

  @Test("a chapter's line considers only breaks on its bar")
  func chapterScopeLimitsTheLine() {
    // The chapter 20:52–38:00 holds no break, so the slot keeps its time-left label.
    #expect(situation(at: 1_300, scope: 1_252...2_280) == nil)
    // A break overlapping the chapter does count.
    #expect(situation(at: 2_295, scope: 1_252...2_300) == .inBreak(secondsLeft: 130))
  }

  // MARK: - Slot precedence

  @Test("a slowed scrub's precision label wins over the break line")
  func precisionWinsOverTheBreakLine() {
    #expect(
      Presentation.centre(
        precisionLabel: "HALF-SPEED", situation: situation(at: 1_150, scrubbing: true),
        isChapter: true, remainingLabel: "34m left") == .precision("HALF-SPEED"))
    #expect(
      Presentation.centre(
        precisionLabel: nil, situation: situation(at: 1_150, scrubbing: true), isChapter: false,
        remainingLabel: nil)
        == .adBreak(.init(full: "Ad break · plays if you let go here", short: "Plays if you let go")))
  }

  @Test("an upcoming break preserves chapter time left")
  func breakLineWinsInAChapter() {
    #expect(
      Presentation.centre(
        precisionLabel: nil, situation: situation(at: 280, scope: 0...1_252), isChapter: true,
        remainingLabel: "53m left")
        == .remaining("53m left"))
  }

  @Test("with no break on a chapter's bar the time left stays, with its rate")
  func timeLeftStaysWithoutABreakOnTheBar() {
    let scope = 1_252.0...2_280
    for rate in [1.0, 1.5] {
      let remaining = PlayerTimeFormatting.bookRemainingLabel(
        currentTime: 1_300, totalDuration: Self.duration, playbackRate: rate, isEpisode: true)
      let centre = Presentation.centre(
        precisionLabel: nil, situation: situation(at: 1_300, scope: scope),
        isChapter: true, remainingLabel: remaining)
      #expect(centre == remaining.map(Presentation.Centre.remaining))
      #expect(centre != nil)
    }
    #expect(
      PlayerTimeFormatting.bookRemainingLabel(
        currentTime: 1_300, totalDuration: Self.duration, playbackRate: 1.5, isEpisode: true)?
        .hasSuffix(" at 1.5×") == true)
  }

  @Test("a chapterless item with no break says nothing, never repeating its remainder")
  func chapterlessWithoutABreakIsEmpty() {
    #expect(
      Presentation.centre(
        precisionLabel: nil, situation: nil, isChapter: false, remainingLabel: "34m left") == nil)
  }

  // MARK: - VoiceOver

  @Test("the VoiceOver clause speaks the same facts")
  func accessibilityClauses() {
    func clause(_ situation: Presentation.Situation?) -> String? {
      situation.flatMap(Presentation.accessibilityClause(for:))
    }
    #expect(clause(situation(at: 1_180)) == "in an ad break, 1 minute 12 seconds left")
    #expect(clause(situation(at: 2_500)) == nil)
    #expect(clause(situation(at: 280)) == nil)
    #expect(clause(situation(at: 1_150, scrubbing: true)) == nil)
  }

  @Test("the scrubber's value appends the clause after the time phrase")
  func accessibilityValueCarriesTheClause() {
    let value = PlayerTimeFormatting.scopedAccessibilityValue(
      currentTime: 280, start: 0, end: Self.duration, totalDuration: Self.duration,
      adBreakClause: "in an ad break, 1 minute left")
    let without = PlayerTimeFormatting.scopedAccessibilityValue(
      currentTime: 280, start: 0, end: Self.duration, totalDuration: Self.duration)
    #expect(value == without + ", in an ad break, 1 minute left")
  }
}
