import Testing

@testable import PlayerCore

/// Sleep after N chapters (ST.2), and the rule shared with End of Chapter that a chapter with
/// under a minute left does not count.
@Suite struct SleepTimerChapterCountTests {

  /// Four 1,000 s chapters on one 4,000 s track, playing from `position` at `now: 0`.
  private static func playing(from position: Double = 0) -> PlayerReducer {
    var reducer = PlayerReducer(now: 0)
    let chapters = PlaybackChapterMap(
      chapters: (0..<4).map { PlaybackChapter(start: Double($0) * 1_000, end: Double($0 + 1) * 1_000) })
    let timeline = try! PlaybackTimeline(tracks: [PlaybackTrack(index: 0, duration: 4_000)])
    let item = PlayerItem(id: "item-1", timeline: timeline, chapters: chapters)
    _ = reducer.handle(.load(item: item, initialGlobalPosition: position, rate: 1.0), now: 0)
    _ = reducer.handle(.ready(generation: 1), now: 0)
    _ = reducer.handle(.play, now: 0)
    return reducer
  }

  @Test func afterTwoChaptersStopsAtTheEndOfTheNextChapter() {
    var reducer = Self.playing(from: 100)

    _ = reducer.handle(.setSleepTimer(.endOfChapters(count: 2)), now: 0)

    #expect(reducer.state.sleepTimer.mode == .endOfChapter(atPosition: 2_000))
    #expect(reducer.state.sleepTimer.chapterCount == 2)
    #expect(reducer.state.sleepTimer.chaptersLeft == 2)
  }

  @Test func oneChapterIsEndOfChapter() {
    var counted = Self.playing(from: 100)
    var plain = Self.playing(from: 100)

    _ = counted.handle(.setSleepTimer(.endOfChapters(count: 1)), now: 0)
    _ = plain.handle(.setSleepTimer(.endOfChapter), now: 0)

    #expect(counted.state.sleepTimer == plain.state.sleepTimer)
    #expect(plain.state.sleepTimer.chapterCount == 1)
  }

  @Test func theCountFallsAsChaptersEnd() {
    var reducer = Self.playing(from: 100)
    _ = reducer.handle(.setSleepTimer(.endOfChapters(count: 3)), now: 0)
    #expect(reducer.state.sleepTimer.compactRemainingText == "3 ch")
    #expect(reducer.state.sleepTimer.accessibleRemainingText == "3 chapters remaining")

    _ = reducer.handle(.positionUpdated(generation: 1, localOffset: 1_500), now: 1_400)

    #expect(reducer.state.sleepTimer.chaptersLeft == 2)
    #expect(reducer.state.sleepTimer.compactRemainingText == "2 ch")

    _ = reducer.handle(.positionUpdated(generation: 1, localOffset: 2_500), now: 2_400)

    #expect(reducer.state.sleepTimer.chaptersLeft == 1)
    #expect(reducer.state.sleepTimer.compactRemainingText == "Chapter")
    #expect(reducer.state.sleepTimer.accessibleRemainingText == "Until end of chapter")
  }

  @Test func itStopsAtTheEndOfTheLastCountedChapter() {
    var reducer = Self.playing(from: 100)
    _ = reducer.handle(.setSleepTimer(.endOfChapters(count: 2)), now: 0)

    let result = reducer.handle(.positionUpdated(generation: 1, localOffset: 2_000), now: 1_900)

    #expect(result.effects.contains(.pause))
    #expect(reducer.state.sleepTimer.mode == .off)
  }

  /// The target is fixed when set: seeking back gives more time, and the count says so.
  @Test func seekingBackCountsTheChapterAgain() {
    var reducer = Self.playing(from: 1_100)
    _ = reducer.handle(.setSleepTimer(.endOfChapters(count: 2)), now: 0)
    #expect(reducer.state.sleepTimer.mode == .endOfChapter(atPosition: 3_000))

    _ = reducer.handle(.pause, now: 10)
    _ = reducer.handle(.seek(toGlobalOffset: 500), now: 11)

    #expect(reducer.state.sleepTimer.mode == .endOfChapter(atPosition: 3_000))
    #expect(reducer.state.sleepTimer.chaptersLeft == 3)
  }

  @Test func aCountPastTheLastChapterStopsAtTheEnd() {
    var reducer = Self.playing(from: 2_100)

    _ = reducer.handle(.setSleepTimer(.endOfChapters(count: 3)), now: 0)

    #expect(reducer.state.sleepTimer.mode == .endOfChapter(atPosition: 4_000))
    #expect(reducer.state.sleepTimer.chaptersLeft == 2)
  }

  @Test func aBookWithoutChaptersStopsAtItsEnd() {
    var reducer = PlayerReducer(now: 0)
    let timeline = try! PlaybackTimeline(tracks: [PlaybackTrack(index: 0, duration: 4_000)])
    _ = reducer.handle(.load(item: PlayerItem(id: "x", timeline: timeline), initialGlobalPosition: 0, rate: 1), now: 0)

    _ = reducer.handle(.setSleepTimer(.endOfChapters(count: 2)), now: 0)

    #expect(reducer.state.sleepTimer.mode == .endOfChapter(atPosition: 4_000))
    #expect(reducer.state.sleepTimer.chaptersLeft == nil)
  }

  @Test func theMenuSeesTheChosenCount() {
    var reducer = Self.playing(from: 100)

    _ = reducer.handle(.setSleepTimer(.endOfChapters(count: 2)), now: 0)

    #expect(PlayerQuickActionsSleepTimerMode(reducer.state.sleepTimer) == .afterChapters(count: 2))
  }

  // MARK: - A chapter almost over

  @Test func aChapterWithUnderAMinuteLeftIsNotCounted() {
    var reducer = Self.playing(from: 970)

    _ = reducer.handle(.setSleepTimer(.endOfChapter), now: 0)

    #expect(reducer.state.sleepTimer.mode == .endOfChapter(atPosition: 2_000))
    #expect(reducer.state.sleepTimer.chaptersLeft == 1)
  }

  @Test func aChapterWithAMinuteLeftStillCounts() {
    var reducer = Self.playing(from: 940)

    _ = reducer.handle(.setSleepTimer(.endOfChapter), now: 0)

    #expect(reducer.state.sleepTimer.mode == .endOfChapter(atPosition: 1_000))
  }

  @Test func theSkippedTailIsNotCountedAsAChapter() {
    var reducer = Self.playing(from: 970)

    _ = reducer.handle(.setSleepTimer(.endOfChapters(count: 2)), now: 0)

    #expect(reducer.state.sleepTimer.mode == .endOfChapter(atPosition: 3_000))
    #expect(reducer.state.sleepTimer.chaptersLeft == 2)
  }

  @Test func theLastChapterAlmostOverStillStopsAtTheEnd() {
    var reducer = Self.playing(from: 3_970)

    _ = reducer.handle(.setSleepTimer(.endOfChapter), now: 0)

    #expect(reducer.state.sleepTimer.mode == .endOfChapter(atPosition: 4_000))
  }

  @Test func theChapterMapAnswersHowManyChaptersAreAhead() {
    let reducer = Self.playing()
    let chapters = reducer.state.item!.chapters
    #expect(chapters.sleepBoundary(chapters: 2, from: 100) == 2_000)
    #expect(chapters.chaptersAhead(from: 100) == 3)
    #expect(chapters.chaptersAhead(from: 970) == 2)
    #expect(chapters.chaptersAhead(from: 3_500) == 0)
  }
}
