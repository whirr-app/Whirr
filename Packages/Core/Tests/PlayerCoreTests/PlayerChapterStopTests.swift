import Testing

@testable import PlayerCore

/// `.setChapterStop(true)` stops at the end of whichever chapter is playing: a chapter of the
/// loaded book is first in Up Next while the book plays whole. A queue row's own segment wins.
@Suite struct PlayerChapterStopTests {

  /// A 10,000s single-file book with chapters at 0, 1,000 and 2,000, loaded at `position`, ready
  /// and playing as of `now: 0`.
  private static func playingBook(at position: Double = 1_500, episodeID: String? = nil) -> PlayerReducer {
    var reducer = PlayerReducer(now: 0)
    let chapters = PlaybackChapterMap(chapters: [
      PlaybackChapter(start: 0, end: 1_000),
      PlaybackChapter(start: 1_000, end: 2_000),
      PlaybackChapter(start: 2_000, end: 10_000),
    ])
    let timeline = try! PlaybackTimeline(tracks: [PlaybackTrack(index: 0, duration: 10_000)])
    let item = PlayerItem(id: "book", episodeID: episodeID, timeline: timeline, chapters: chapters)
    _ = reducer.handle(.load(item: item, initialGlobalPosition: position, rate: 1.0), now: 0)
    _ = reducer.handle(.ready(generation: 1), now: 0)
    _ = reducer.handle(.play, now: 0)
    return reducer
  }

  private static func reached(_ result: PlayerStepResult) -> [PlaybackProgressEvent] {
    result.progressEvents.filter { $0.segmentEnd == .reached }
  }

  @Test func thePlayingChapterStopsAtItsEndAndSaysSo() {
    var reducer = Self.playingBook()
    let armed = reducer.handle(.setChapterStop(true), now: 0)
    #expect(armed.effects == [.setBoundary(localOffset: 2_000)])

    let result = reducer.handle(.positionUpdated(generation: 1, localOffset: 2_000.7), now: 500.7)

    #expect(reducer.state.phase == .paused)
    #expect(reducer.state.globalPosition == 2_000)
    #expect(Self.reached(result).count == 1)
    #expect(result.progressEvents.contains { $0.phase == .ended } == false)
  }

  @Test func theStopFollowsTheListenerIntoAnotherChapter() {
    var reducer = Self.playingBook()
    _ = reducer.handle(.setChapterStop(true), now: 0)

    _ = reducer.handle(.seek(toGlobalOffset: 500), now: 1)
    #expect(reducer.segment?.end == 1_000)

    _ = reducer.handle(.nextChapter, now: 2)
    #expect(reducer.segment?.end == 2_000)

    _ = reducer.handle(.skip(by: -30), now: 3)
    #expect(reducer.segment?.end == 1_000)
  }

  @Test func afterTheStopTheNextChapterStopsTooWhileItIsAsked() {
    var reducer = Self.playingBook()
    _ = reducer.handle(.setChapterStop(true), now: 0)
    _ = reducer.handle(.positionUpdated(generation: 1, localOffset: 2_000), now: 500)
    #expect(reducer.state.phase == .paused)

    // The next chapter is the last: it ends where the book does, so it is not armed.
    #expect(reducer.segment == nil)
    _ = reducer.handle(.seek(toGlobalOffset: 200), now: 501)
    #expect(reducer.segment?.end == 1_000)
  }

  @Test func turningItOffLetsTheBookPlayOn() {
    var reducer = Self.playingBook()
    _ = reducer.handle(.setChapterStop(true), now: 0)
    let cleared = reducer.handle(.setChapterStop(false), now: 1)

    #expect(reducer.segment == nil)
    #expect(cleared.effects == [.setBoundary(localOffset: nil)])
    let result = reducer.handle(.positionUpdated(generation: 1, localOffset: 2_001), now: 501)
    #expect(reducer.state.phase == .playing)
    #expect(Self.reached(result).isEmpty)
  }

  @Test func aQueueRowsSegmentWinsAndOutlivesTheChapterStop() {
    var reducer = Self.playingBook()
    _ = reducer.handle(.setSegment(start: 1_000, end: 1_800), now: 0)
    _ = reducer.handle(.setChapterStop(true), now: 1)
    #expect(reducer.segment == PlayerSegment(start: 1_000, end: 1_800))

    _ = reducer.handle(.setChapterStop(false), now: 2)
    #expect(reducer.segment == PlayerSegment(start: 1_000, end: 1_800))
  }

  @Test func theLastChapterIsNotArmed() {
    var reducer = Self.playingBook(at: 2_500)
    _ = reducer.handle(.setChapterStop(true), now: 0)
    #expect(reducer.segment == nil)
  }

  @Test func anEpisodeIsNotArmed() {
    var reducer = Self.playingBook(episodeID: "episode")
    _ = reducer.handle(.setChapterStop(true), now: 0)
    #expect(reducer.segment == nil)
  }

  @Test func aReloadOfTheSameTitleKeepsItAndAnotherTitleDropsIt() {
    var reducer = Self.playingBook()
    _ = reducer.handle(.setChapterStop(true), now: 0)
    let item = reducer.state.item!

    _ = reducer.handle(.load(item: item, initialGlobalPosition: 1_600, rate: 1.0), now: 1)
    #expect(reducer.segment?.end == 2_000)

    let other = PlayerItem(id: "other", timeline: item.timeline, chapters: item.chapters)
    _ = reducer.handle(.load(item: other, initialGlobalPosition: 1_600, rate: 1.0), now: 2)
    _ = reducer.handle(.ready(generation: 3), now: 2)
    #expect(reducer.segment == nil)
  }
}
