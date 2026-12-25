import AppModel
import Foundation
import Persistence
import Testing

@testable import Whirr

/// Each row's one time fact and the header's count and total, at 1×.
@Suite("Up Next row time and header total")
struct ListeningQueueSheetTimeTests {
  private typealias Presentation = ListeningQueueSheetPresentation

  private static func row(
    _ id: Int64, duration: Double? = nil, progress: Double? = nil, finished: Bool = false,
    chapter: ListeningQueueChapter? = nil, tombstone: Bool = false
  ) -> ListeningQueueItem {
    ListeningQueueItem(
      id: id, position: Int(id), identity: ListeningIdentity.audiobook(itemID: "book-\(id)")!,
      primaryTitle: "Row \(id)", secondaryTitle: "Author", category: .audiobook,
      isTombstone: tombstone, chapter: chapter, durationSeconds: duration,
      progressSeconds: progress, isFinished: finished)
  }

  private static func rows(_ items: ListeningQueueItem...) -> [ListeningQueueViewPresentation.Row] {
    ListeningQueueViewPresentation.rows(items)
  }

  @Test("an unstarted row states its length")
  func unstartedRowStatesLength() throws {
    let row = try #require(Self.rows(Self.row(1, duration: 2_880)).first)
    #expect(Presentation.remainingSeconds(for: row) == 2_880)
    #expect(Presentation.progressFraction(for: row) == nil)
    #expect(Presentation.timeText(for: row) == "48m")
  }

  @Test("a started row states what is left and draws its progress")
  func startedRowStatesRemainder() throws {
    let row = try #require(Self.rows(Self.row(1, duration: 3_600, progress: 1_740)).first)
    #expect(Presentation.remainingSeconds(for: row) == 1_860)
    #expect(Presentation.progressFraction(for: row) == 1_740.0 / 3_600)
    #expect(Presentation.timeText(for: row) == "31m left")
  }

  @Test("a finished row plays from the start, so it states its whole length")
  func finishedRowStatesLength() throws {
    let row = try #require(
      Self.rows(Self.row(1, duration: 3_600, progress: 3_600, finished: true)).first)
    #expect(Presentation.remainingSeconds(for: row) == 3_600)
    #expect(Presentation.progressFraction(for: row) == nil)
  }

  @Test("a chapter row times its bounds, and the book's position only inside them")
  func chapterRowUsesBounds() throws {
    let chapter = ListeningQueueChapter(start: 1_000, end: 2_800, title: "Four")
    let outside = try #require(
      Self.rows(Self.row(1, duration: 36_000, progress: 600, chapter: chapter)).first)
    #expect(Presentation.remainingSeconds(for: outside) == 1_800)
    #expect(Presentation.progressFraction(for: outside) == nil)

    let inside = try #require(
      Self.rows(Self.row(1, duration: 36_000, progress: 1_900, chapter: chapter)).first)
    #expect(Presentation.remainingSeconds(for: inside) == 900)
    #expect(Presentation.progressFraction(for: inside) == 0.5)
  }

  @Test("a row with no known length has no time fact")
  func unknownLength() throws {
    let row = try #require(Self.rows(Self.row(1)).first)
    #expect(Presentation.remainingSeconds(for: row) == nil)
    #expect(Presentation.timeText(for: row) == nil)
  }

  @Test("the header counts every row and totals what is left in the live ones")
  func headerTotals() {
    let summary = Presentation.headerSummary(
      rows: Self.rows(
        Self.row(1, duration: 3_600, progress: 600), Self.row(2, duration: 1_800),
        Self.row(3, duration: 9_000, tombstone: true)))
    #expect(summary?.text == "3 items · 1h 20m")
    #expect(summary?.accessibilityLabel == "3 items, 1 hr 20 min")
  }

  @Test("an unknown length makes the total a floor")
  func headerFloor() {
    let summary = Presentation.headerSummary(
      rows: Self.rows(Self.row(1, duration: 3_600), Self.row(2)))
    #expect(summary?.text == "2 items · 1h+")
    #expect(summary?.accessibilityLabel == "2 items, at least 1 hr")
  }

  @Test("one row reads singular, and no known length leaves the count alone")
  func headerCountOnly() {
    #expect(Presentation.headerSummary(rows: Self.rows(Self.row(1)))?.text == "1 item")
    #expect(Presentation.headerSummary(rows: []) == nil)
  }
}
