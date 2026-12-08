import PlayerCore
import Testing

@testable import Whirr

@Suite("Sleep timer sheet chapters")
struct SleepTimerSheetChaptersTests {
  @Test("the chapters mode counts to the book's last chapter, and only for a book with chapters")
  func chaptersModeAvailability() {
    let chapters = PlaybackChapterMap(
      chapters: (0..<4).map { PlaybackChapter(start: Double($0) * 1_000, end: Double($0 + 1) * 1_000) })
    #expect(SleepTimerSheetChapters.maximumChapters(chapters: chapters, position: 100, isEpisode: false) == 4)
    #expect(SleepTimerSheetChapters.maximumChapters(chapters: chapters, position: 100, isEpisode: true) == nil)
    #expect(
      SleepTimerSheetChapters.maximumChapters(
        chapters: PlaybackChapterMap(chapters: []), position: 0, isEpisode: false) == nil)
  }

  @Test("a restored book not yet loaded counts from its stored chapters and saved position")
  func restoredBookOffersTheChaptersMode() {
    let chapters = PlaybackChapterMap(
      chapters: (0..<4).map { PlaybackChapter(start: Double($0) * 1_000, end: Double($0 + 1) * 1_000) })
    #expect(
      SleepTimerSheetChapters.maximumChapters(
        live: nil, livePosition: 0, isEpisode: false,
        restored: chapters, restoredPosition: { 2_100 }) == 2)
    #expect(
      SleepTimerSheetChapters.maximumChapters(
        live: chapters, livePosition: 100, isEpisode: false,
        restored: nil, restoredPosition: { 0 }) == 4)
    #expect(
      SleepTimerSheetChapters.maximumChapters(
        live: nil, livePosition: 0, isEpisode: false, restored: nil, restoredPosition: { 0 }) == nil)
  }
}
