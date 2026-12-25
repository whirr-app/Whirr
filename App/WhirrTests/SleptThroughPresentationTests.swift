import AppModel
import Foundation
import Persistence
import Testing

@testable import Whirr

@Suite("Slept-through sheet presentation")
struct SleptThroughPresentationTests {
  private let utc = TimeZone(identifier: "UTC")!
  private let britain = Locale(identifier: "en_GB")
  private let onset = Date(timeIntervalSince1970: 1_800_000_000)  // 08:00 UTC

  /// The locale's own short time, so the tests pin the time zone and the wording, not CLDR's
  /// choice of "07:56" or "7:56", which differs between OS releases.
  private func short(_ date: Date) -> String {
    date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: britain, timeZone: utc))
  }

  // MARK: - Timestamps

  @Test func aPlacedParagraphShowsTheClockTimeItPlayedAt() {
    let played = onset.addingTimeInterval(-4 * 60)
    #expect(
      TranscriptTimestampButton.text(
        start: 1_000, countingBackFrom: 1_600, clockTime: played, timeZone: utc, locale: britain)
        == short(played))
    #expect(
      TranscriptTimestampButton.accessibilityLabel(
        start: 1_000, countingBackFrom: 1_600, clockTime: played, timeZone: utc, locale: britain)
        == "Play from \(short(played))")
  }

  @Test func aParagraphTheTraceCannotPlaceCountsBackAsLookBack() {
    #expect(
      TranscriptTimestampButton.text(start: 1_000, countingBackFrom: 1_750, clockTime: nil)
        == "\u{2212}12:30")
    #expect(
      TranscriptTimestampButton.accessibilityLabel(
        start: 1_000, countingBackFrom: 1_750, clockTime: nil)
        == "Play from 12 minutes, 30 seconds back")
  }

  @Test func theClockStyleAsksTheWindowAndLookBacksStyleDoesNot() {
    let style = LookBackSheetStyle(title: "T", timestamps: .clock { $0 == 10 ? Date.distantPast : nil })
    #expect(style.clockTime(at: 10) == .distantPast)
    #expect(style.clockTime(at: 11) == nil)
    #expect(LookBackSheetStyle.lookBack.clockTime(at: 10) == nil)
    #expect(LookBackSheetStyle.lookBack.showsLater == false)
    #expect(LookBackSheetStyle.lookBack.marker == nil)
  }

  // MARK: - The onset divider

  private func paragraphs(_ starts: [Double]) -> TranscriptParagraphs {
    // Sentences far enough apart that each starts its own paragraph.
    TranscriptParagraphs(
      words: starts.map { StoredTranscriptWord(text: "At \(Int($0)).", start: $0, end: $0 + 1) })
  }

  @Test func theDividerGoesBeforeTheParagraphHoldingTheOnset() {
    let text = paragraphs([100, 200, 300])
    #expect(text.paragraphs.count == 3)
    let marker = LookBackSheetStyle.Marker(position: 250, text: "")
    #expect(marker.paragraphIndex(in: text) == 1)
    #expect(LookBackSheetStyle.Marker(position: 100, text: "").paragraphIndex(in: text) == 0)
    #expect(LookBackSheetStyle.Marker(position: 301, text: "").paragraphIndex(in: text) == 2)
  }

  @Test func anOnsetOutsideTheTextHasNoDivider() {
    let text = paragraphs([100, 200, 300])
    #expect(LookBackSheetStyle.Marker(position: 99, text: "").paragraphIndex(in: text) == nil)
    #expect(LookBackSheetStyle.Marker(position: 302, text: "").paragraphIndex(in: text) == nil)
    #expect(LookBackSheetStyle.Marker(position: 150, text: "").paragraphIndex(in: .empty) == nil)
  }

  // MARK: - Copy

  @Test func theDividerNamesTheOnset() {
    #expect(short(onset).contains("8:00"), "the onset is read in UTC, not the test machine's zone")
    #expect(
      SleptThroughCopy.fellAsleep(onset: onset, timeZone: utc, locale: britain) == "Fell asleep around \(short(onset))")
    #expect(SleptThroughCopy.title == "Where You Drifted Off")
  }

  /// The banner's button opens Look Back's text, so it borrows Look Back's name and symbol.
  @Test func theBannerButtonIsLookBack() {
    #expect(SleptThroughCopy.lookBack == LookBackCopy.menuTitle)
    #expect(SleptThroughCopy.lookBackSymbol == LookBackCopy.menuSymbol)
  }

  /// The suggested start says how far before the onset it sits, by the clock, so the two times on
  /// the page explain each other.
  @Test func theStartCaptionNamesItsGapBeforeTheOnset() {
    #expect(
      SleptThroughCopy.startHere(landing: onset.addingTimeInterval(-120), onset: onset)
        == "Start here, 2 min before you fell asleep")
    #expect(
      SleptThroughCopy.startHere(landing: onset.addingTimeInterval(-20), onset: onset)
        == "Start here, just before you fell asleep")
    #expect(SleptThroughCopy.startHere(landing: nil, onset: onset) == "Start here")
  }

  /// The way back to the suggested start names its caption, not a time or "your place": the book
  /// stopped far later, where the timer ran out, and a clock time reads as a book position.
  @Test func theWayBackNamesTheStartCaption() {
    #expect(SleptThroughCopy.backToStart == "Back to Start Here")
    #expect(SleptThroughCopy.startHere(landing: nil, onset: onset).hasPrefix("Start here"))
  }

  // MARK: - When it starts

  /// A loaded book: downloaded on any link, streamed only off cellular and Low Data Mode.
  @Test func aLoadedBookIsPrefetchedAndAStreamedOneOnlyOffAMeteredLink() {
    #expect(SleptThroughPresentation.prefetches(isDownloaded: true, isLoaded: true, isMetered: true))
    #expect(SleptThroughPresentation.prefetches(isDownloaded: true, isLoaded: true, isMetered: false))
    #expect(SleptThroughPresentation.prefetches(isDownloaded: false, isLoaded: true, isMetered: false))
    #expect(SleptThroughPresentation.prefetches(isDownloaded: false, isLoaded: true, isMetered: true) == false)
    #expect(SleptThroughPresentation.prefetches(isDownloaded: true, isLoaded: false, isMetered: false) == false)
    #expect(SleptThroughPresentation.prefetches(isDownloaded: false, isLoaded: false, isMetered: false) == false)
  }
}
