import Foundation
import PlayerCore
import SyncEngine
import Testing

@testable import Whirr

/// `ItemDetailHistoryPresentation` turns newest-first `ListeningHistoryEntry` values into days of
/// sittings. `now`, `calendar` and `locale` are injected in
/// every test, so day titles and clock labels do not depend on the wall clock or the device.
struct ItemDetailHistoryPresentationTests {
  // MARK: - Days

  @Test("days are titled Today, Yesterday, a weekday date, and a dated year when not this year")
  func dayTitles() {
    let now = Self.date(2026, 12, 8, 18)
    let entries = [
      Self.entry("today", Self.date(2026, 12, 8, 9)),
      Self.entry("yesterday", Self.date(2026, 12, 7, 9)),
      Self.entry("this-year", Self.date(2026, 12, 5, 9)),
      Self.entry("last-year", Self.date(2025, 12, 5, 9)),
    ]

    let days = Self.days(entries, now: now)

    #expect(days.map(\.title) == ["Today", "Yesterday", "Saturday 5 Dec", "Friday, 5 Dec 2025"])
  }

  @Test("days and the sittings within a day are newest first")
  func newestFirst() {
    let now = Self.date(2026, 12, 8, 23)
    let entries = [
      Self.entry("evening", Self.date(2026, 12, 8, 19)),
      Self.entry("morning", Self.date(2026, 12, 8, 8)),
      Self.entry("older", Self.date(2026, 12, 1, 8)),
    ]

    let days = Self.days(entries, now: now)

    #expect(days.map { $0.sittings.map(\.id) } == [["evening", "morning"], ["older"]])
  }

  @Test("a sitting that runs past midnight files under the day it started")
  func sittingAcrossMidnight() {
    let now = Self.date(2026, 12, 8, 12)
    let entries = [Self.entry("late", Self.date(2026, 12, 6, 23, 50), listened: 3_600)]

    let days = Self.days(entries, now: now)

    #expect(days.map(\.title) == ["Sunday 6 Dec"])
  }

  // MARK: - Sittings

  @Test("sessions with the same start time merge into one sitting")
  func equalStartsMerge() {
    let start = Self.date(2026, 12, 5, 19, 13)
    let entries = [
      Self.entry("second", start, from: 1_637, to: 4_534, listened: 1_140),
      Self.entry("first", start, from: 0, to: 1_637, listened: 60),
    ]

    let sittings = Self.sittings(entries)

    #expect(sittings.map(\.id) == ["second"])
    #expect(sittings[0].summaryLabel == "20 min listened in 2 sessions")
  }

  @Test("a session 9 minutes after the last one ended joins it; 11 minutes starts a new sitting")
  func mergeGap() {
    let first = Self.date(2026, 12, 5, 9)
    let firstEnd = first.addingTimeInterval(600)
    let joined = Self.sittings([
      Self.entry("next", firstEnd.addingTimeInterval(9 * 60)),
      Self.entry("first", first, listened: 600),
    ])
    let separate = Self.sittings([
      Self.entry("next", firstEnd.addingTimeInterval(11 * 60)),
      Self.entry("first", first, listened: 600),
    ])

    #expect(joined.map(\.id) == ["next"])
    #expect(separate.map(\.id) == ["next", "first"])
  }

  @Test("sessions on different days never merge, however close")
  func noMergeAcrossDays() {
    let entries = [
      Self.entry("after", Self.date(2026, 12, 6, 0, 2)),
      Self.entry("before", Self.date(2026, 12, 5, 23, 55), listened: 240),
    ]

    let days = Self.days(entries, now: Self.date(2026, 12, 8, 12))

    #expect(days.map { $0.sittings.map(\.id) } == [["after"], ["before"]])
  }

  // MARK: - Clock

  @Test("the clock label is the first session's start in the locale's short time")
  func clockLabel() {
    let entries = [
      Self.entry("second", Self.date(2026, 12, 5, 19, 20)),
      Self.entry("first", Self.date(2026, 12, 5, 19, 13), listened: 300),
    ]

    #expect(Self.sittings(entries)[0].clockLabel == "19:13")
  }

  // MARK: - Chapters covered

  @Test("a sitting inside one chapter names it once; across chapters it names both ends")
  func placeLabels() {
    let inside = Self.sittings([Self.entry("s", Self.day, from: 1_010, to: 1_500)], book: Self.book)
    let across = Self.sittings([Self.entry("s", Self.day, from: 500, to: 2_500)], book: Self.book)

    #expect(inside[0].placeLabel == "Tiddler")
    #expect(across[0].placeLabel == "What the Ladybird Heard → Chapter 3")
  }

  @Test("a position on a start, in a gap, before the first or past the last chapter still names one")
  func chapterLookupEdges() {
    let book = ItemDetailHistoryBook(
      chapterMap: PlaybackChapterMap(chapters: [
        PlaybackChapter(title: "One", start: 100, end: 900),
        PlaybackChapter(title: "Two", start: 1_000, end: 2_000),
      ]),
      durationSeconds: 2_000)

    func place(_ start: Double, _ end: Double) -> String? {
      Self.sittings([Self.entry("s", Self.day, from: start, to: end)], book: book)[0].placeLabel
    }

    #expect(place(1_000, 1_000) == "Two")
    #expect(place(950, 950) == "One")
    #expect(place(50, 60) == "One")
    #expect(place(2_500, 2_600) == "Two")
  }

  @Test("nil and blank chapter titles read as Chapter N")
  func untitledChapters() {
    let book = ItemDetailHistoryBook(
      chapterMap: PlaybackChapterMap(chapters: [
        PlaybackChapter(title: nil, start: 0, end: 10),
        PlaybackChapter(title: "  ", start: 10, end: 20),
      ]),
      durationSeconds: 20)

    let sittings = Self.sittings([Self.entry("s", Self.day, from: 5, to: 15)], book: book)

    #expect(sittings[0].placeLabel == "Chapter 1 → Chapter 2")
  }

  @Test("a book built from unsorted chapters with a zero-length one sorts them and drops it")
  func bookUsesTheMapsOrder() {
    let book = ItemDetailHistoryBook(
      chapterMap: PlaybackChapterMap(chapters: [
        PlaybackChapter(title: "Second", start: 100, end: 200),
        PlaybackChapter(title: "Empty", start: 150, end: 150),
        PlaybackChapter(title: "First", start: 0, end: 100),
      ]),
      durationSeconds: 200)

    #expect(book.chapters.map(\.title) == ["First", "Second"])
    #expect(Self.sittings([Self.entry("s", Self.day, from: 160, to: 170)], book: book)[0].placeLabel == "Second")
  }

  @Test("with no chapters there is no place label")
  func noChapters() {
    let sittings = Self.sittings([Self.entry("s", Self.day, from: 10, to: 20)], book: .none)

    #expect(sittings[0].placeLabel == nil)
  }

  // MARK: - Spans

  @Test("spans are fractions of the book's duration, sorted, with overlaps merged")
  func spansAreFractions() {
    let entries = [
      Self.entry("c", Self.day.addingTimeInterval(120), from: 3_000, to: 3_500),
      Self.entry("b", Self.day.addingTimeInterval(60), from: 400, to: 1_000),
      Self.entry("a", Self.day, from: 0, to: 500),
    ]

    let spans = Self.sittings(entries, book: Self.book)[0].spans

    #expect(spans == [0...0.25, 0.75...0.875])
  }

  @Test("a missing, zero or non-finite duration falls back to the last chapter's end")
  func durationFallback() {
    for duration in [nil, 0, Double.nan, Double.infinity] as [Double?] {
      let book = ItemDetailHistoryBook(chapterMap: Self.book.chapterMap, durationSeconds: duration)
      let spans = Self.sittings([Self.entry("s", Self.day, from: 0, to: 1_500)], book: book)[0].spans
      #expect(spans == [0...0.375])
    }
  }

  @Test("no chapters and no duration gives no spans")
  func noLengthNoSpans() {
    #expect(Self.sittings([Self.entry("s", Self.day, from: 0, to: 100)], book: .none)[0].spans.isEmpty)
  }

  @Test("a session that ends before it starts spans its range; one past the end is clamped")
  func reversedAndClamped() {
    let reversed = Self.sittings([Self.entry("s", Self.day, from: 2_000, to: 1_000)], book: Self.book)
    let beyond = Self.sittings([Self.entry("s", Self.day, from: 3_000, to: 9_000)], book: Self.book)

    #expect(reversed[0].spans == [0.25...0.5])
    #expect(beyond[0].spans == [0.75...1])
  }

  // MARK: - Summary, resume and the not-recorded case

  @Test("the summary uses minutes, the hour form, and one minute for a short sitting")
  func summaryForms() {
    #expect(Self.sittings([Self.entry("s", Self.day, listened: 1_020)])[0].summaryLabel == "17 min listened")
    #expect(Self.sittings([Self.entry("s", Self.day, listened: 4_500)])[0].summaryLabel == "1 hr 15 min listened")
    #expect(Self.sittings([Self.entry("s", Self.day, listened: 30)])[0].summaryLabel == "1 min listened")
  }

  @Test("a sitting with no recorded positions says so and draws nothing")
  func notRecorded() {
    let sittings = Self.sittings([Self.entry("s", Self.day, from: 0, to: 0, listened: 1_020)], book: Self.book)

    #expect(sittings[0].placeLabel == nil)
    #expect(sittings[0].spans.isEmpty)
    #expect(sittings[0].summaryLabel == "17 min listened, place not recorded")
  }

  @Test("resuming a sitting starts where its first session started")
  func resumePosition() {
    let entries = [
      Self.entry("second", Self.day.addingTimeInterval(60), from: 1_637, to: 4_534),
      Self.entry("first", Self.day, from: 12, to: 1_637),
    ]

    #expect(Self.sittings(entries)[0].resumePosition == 12)
  }

  @Test("the accessibility label reads the sitting as one sentence")
  func accessibilityLabel() {
    let start = Self.date(2026, 12, 5, 19, 13)
    let entries = [
      Self.entry("second", start, from: 1_100, to: 2_500, listened: 1_140),
      Self.entry("first", start, from: 0, to: 1_100, listened: 60),
    ]

    let days = Self.days(entries, now: Self.date(2026, 12, 8, 12), book: Self.book)

    #expect(
      days[0].sittings[0].accessibilityLabel
        == "Saturday 5 December, 19:13. What the Ladybird Heard to Chapter 3. "
        + "20 min listened in 2 sessions.")
  }

  @Test("no label carries a middle dot")
  func noMiddleDots() {
    let entries = [
      Self.entry("a", Self.date(2026, 12, 8, 9), from: 0, to: 2_500, listened: 4_500),
      Self.entry("b", Self.date(2026, 12, 8, 8, 55), from: 0, to: 0, listened: 60),
      Self.entry("c", Self.date(2025, 3, 1, 22), from: 10, to: 20),
    ]

    let days = Self.days(entries, now: Self.date(2026, 12, 8, 12), book: Self.book)
    let labels =
      days.map(\.title)
      + days.flatMap(\.sittings).flatMap {
        [$0.clockLabel, $0.placeLabel ?? "", $0.summaryLabel, $0.accessibilityLabel]
      }

    #expect(labels.allSatisfy { $0.contains("·") == false })
  }

  @MainActor
  @Test("the clock moves below the place label at accessibility sizes and only there")
  func clockStacksAtAccessibilitySizes() {
    #expect(ItemDetailHistorySection.stacksClock(at: .accessibility1))
    #expect(ItemDetailHistorySection.stacksClock(at: .xxxLarge) == false)
  }
}

// MARK: - Fixtures

extension ItemDetailHistoryPresentationTests {
  static let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    calendar.locale = locale
    return calendar
  }()

  static let locale = Locale(identifier: "en_GB")

  /// A fixed afternoon, for tests that do not care which day a sitting falls on.
  static let day = date(2026, 12, 1, 14)

  /// Four chapters over 4,000 seconds; the third is untitled.
  static let book = ItemDetailHistoryBook(
    chapterMap: PlaybackChapterMap(chapters: [
      PlaybackChapter(title: "What the Ladybird Heard", start: 0, end: 1_000),
      PlaybackChapter(title: "Tiddler", start: 1_000, end: 2_000),
      PlaybackChapter(title: nil, start: 2_000, end: 3_000),
      PlaybackChapter(title: "Stick Man", start: 3_000, end: 4_000),
    ]),
    durationSeconds: 4_000)

  static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
  }

  static func entry(
    _ id: String, _ startedAt: Date, from start: Double = 0, to end: Double = 10, listened: Double = 60
  ) -> ListeningHistoryEntry {
    ListeningHistoryEntry(
      sessionId: id, startedAt: startedAt, startPosition: start, endPosition: end, listenedSeconds: listened)
  }

  static func days(
    _ entries: [ListeningHistoryEntry], now: Date, book: ItemDetailHistoryBook = .none
  ) -> [ItemDetailHistoryDay] {
    ItemDetailHistoryPresentation.days(
      entries: entries, book: book, now: now, calendar: calendar, locale: locale)
  }

  /// The sittings of every day, newest first, for tests that are not about day grouping.
  static func sittings(
    _ entries: [ListeningHistoryEntry], book: ItemDetailHistoryBook = .none
  ) -> [ItemDetailHistorySitting] {
    days(entries, now: date(2026, 12, 8, 12), book: book).flatMap(\.sittings)
  }
}
