import Foundation
import Persistence
import Testing

@testable import AppModel

/// The ebook's place on the audio's scale through matching chapters (chapter-aligned offers plan
/// §3.2). The fixture is "A Trade of Blood" as it stood on the phone on 2026-11-30, when the
/// whole-book fractions put the two places 20 minutes apart at the same sentence.
@Suite struct FormatAlignmentTests {
  static let duration = 50_820.855147

  static let chapters: [StoredItemChapter] = [
    (0, 0.0, "Opening Credits"), (3, 62.556, "Introduction"),
    (4, 218.871, "Part I: A Most Curated Butchering - Chapter 1"),
    (12, 10_390.144, "Part II: Fortune and Her Trail of Dead - Chapter 9"),
    (15, 15_379.374, "Chapter 12"), (16, 17_040.835, "Chapter 13"),
    (17, 18_474.97, "Chapter 14"), (18, 20_433.783, "Part III: Calm, Calm - Chapter 15"),
    (39, 50_316.574, "Author's Note"), (40, 50_773.864, "End Credits"),
  ].map { StoredItemChapter(serverChapterId: $0.0, position: $0.0, start: $0.1, end: 0, title: $0.2) }

  static let contents: [StoredEbookTOCEntry] = [
    (0, 0.0, "Cover"), (4, 0.014084507042253521, "Contents"),
    (10, 0.036619718309859155, "Introduction"),
    (11, 0.042253521126760563, "Part I: A Most Curated Butchering"),
    (12, 0.04507042253521127, "Chapter 1"),
    (20, 0.23661971830985915, "Part II: Fortune and Her Trail of Dead"),
    (21, 0.23943661971830985, "Chapter 9"), (24, 0.3323943661971831, "Chapter 12"),
    (25, 0.36056338028169016, "Chapter 13"), (26, 0.38873239436619717, "Chapter 14"),
    (27, 0.42535211267605633, "Part III: Calm, Calm"), (28, 0.42816901408450703, "Chapter 15"),
    (52, 0.9830985915492958, "Author’s Note"), (53, 0.9943661971830986, "About the Author"),
  ].map {
    StoredEbookTOCEntry(position: $0.0, title: $0.2, href: nil, depth: 0, startProgression: $0.1)
  }

  private static func place(
    _ progress: Double, contents: [StoredEbookTOCEntry] = contents,
    chapters: [StoredItemChapter] = chapters
  ) -> AlignedEbookPlace {
    FormatAlignment.ebookPlace(progress, contents: contents, chapters: chapters, duration: duration)
  }

  private static func entry(_ title: String, _ progression: Double?) -> StoredEbookTOCEntry {
    StoredEbookTOCEntry(position: 0, title: title, href: nil, depth: 0, startProgression: progression)
  }

  private static func chapter(_ title: String?, _ start: Double) -> StoredItemChapter {
    StoredItemChapter(serverChapterId: 0, position: 0, start: start, end: 0, title: title)
  }

  @Test func theSameSentenceInBothFormatsIsTheSamePlace() {
    let place = Self.place(0.38403755868544598)
    #expect(place.isAligned)
    #expect(abs(place.fraction * Self.duration - 18_232) < 10)
  }

  @Test func aJoinedPartAndChapterTitleMatchesBothEntries() {
    let knots = FormatAlignment.knots(
      contents: Self.contents, chapters: Self.chapters, duration: Self.duration)
    #expect(knots.contains(.init(progression: 0.042253521126760563, time: 218.871)))
    #expect(knots.contains(.init(progression: 0.04507042253521127, time: 218.871)))
  }

  @Test func curlyAndStraightApostrophesMatch() {
    let knots = FormatAlignment.knots(
      contents: Self.contents, chapters: Self.chapters, duration: Self.duration)
    #expect(knots.last == .init(progression: 0.9830985915492958, time: 50_316.574))
  }

  @Test func romanChapterNumbersMatchArabicOnes() {
    #expect(FormatAlignment.normalised("Chapter IV") == "chapter 4")
    #expect(FormatAlignment.normalised("Part One: Book XII") == "part one book 12")
    #expect(FormatAlignment.normalised("I Am Chapter iiii") == "i am chapter iiii")
    #expect(FormatAlignment.normalised("Chapter mix") == "chapter 1009")
    #expect(FormatAlignment.romanValue("ic") == nil)

    let knots = FormatAlignment.knots(
      contents: [Self.entry("Chapter IX", 0.5)], chapters: [Self.chapter("Chapter 9", 24_000)],
      duration: Self.duration)
    #expect(knots == [.init(progression: 0.5, time: 24_000)])
  }

  @Test func nothingToMatchKeepsTheEbooksOwnFraction() {
    #expect(Self.place(0.384, contents: []) == .init(fraction: 0.384, isAligned: false))
    #expect(Self.place(0.384, chapters: []) == .init(fraction: 0.384, isAligned: false))
    let unmatched = [Self.entry("Prologue", 0.01)]
    #expect(Self.place(1.4, contents: unmatched) == .init(fraction: 1, isAligned: false))
  }

  @Test func anImplausibleMatchIsSkippedAndLaterMatchesStillLand() {
    let contents = [Self.entry("Notes", 0.05), Self.entry("Chapter 13", 0.36)]
    let chapters = [
      Self.chapter("Chapter 13", 17_000), Self.chapter("Notes", 50_000),
    ]
    let knots = FormatAlignment.knots(
      contents: contents, chapters: chapters, duration: Self.duration)
    #expect(knots == [.init(progression: 0.36, time: 17_000)])
  }

  @Test func aMatchGoingBackwardsIsSkipped() {
    let contents = [
      Self.entry("Chapter 2", 0.2), Self.entry("Chapter 1", 0.25), Self.entry("Chapter 3", 0.3),
    ]
    let chapters = [
      Self.chapter("Chapter 1", 9_000), Self.chapter("Chapter 2", 10_000),
      Self.chapter("Chapter 3", 15_000),
    ]
    let knots = FormatAlignment.knots(
      contents: contents, chapters: chapters, duration: Self.duration)
    #expect(knots.map(\.time) == [10_000, 15_000])
  }

  @Test func entriesSharingAResourceMakeOneKnot() {
    let contents = [Self.entry("Chapter 1", 0.1), Self.entry("Chapter 2", 0.1)]
    let chapters = [Self.chapter("Chapter 1", 5_000), Self.chapter("Chapter 2", 6_000)]
    let knots = FormatAlignment.knots(
      contents: contents, chapters: chapters, duration: Self.duration)
    #expect(knots == [.init(progression: 0.1, time: 5_000)])
  }

  @Test func anUntitledAudioChapterNeverMatches() {
    let knots = FormatAlignment.knots(
      contents: [Self.entry("Chapter 1", 0.1)], chapters: [Self.chapter(nil, 5_000)],
      duration: Self.duration)
    #expect(knots.isEmpty)
  }

  @Test func pastTheLastMatchRunsToTheEnd() {
    #expect(Self.place(1).fraction == 1)
    let halfwayToEnd = Self.place((0.9830985915492958 + 1) / 2).fraction * Self.duration
    #expect(abs(halfwayToEnd - (50_316.574 + Self.duration) / 2) < 0.01)
  }

  @Test func aPlaceOnAKnotTakesItsTime() {
    #expect(abs(Self.place(0.36056338028169016).fraction * Self.duration - 17_040.835) < 0.001)
  }

  @Test func theRecencyAlignsOnlyWithAPositionAndALength() {
    let aligned = StoredFormatRecency(
      lastListenedAt: nil, lastReadAt: nil, audioPosition: 18_232,
      durationSeconds: Self.duration, ebookProgress: 0.38403755868544598,
      audioChapters: Self.chapters, ebookContents: Self.contents)
    #expect(aligned.alignedEbookPlace?.isAligned == true)

    let noPosition = StoredFormatRecency(
      lastListenedAt: nil, lastReadAt: nil, audioPosition: 0, durationSeconds: Self.duration,
      ebookProgress: nil, audioChapters: Self.chapters, ebookContents: Self.contents)
    #expect(noPosition.alignedEbookPlace == nil)

    let noLength = StoredFormatRecency(
      lastListenedAt: nil, lastReadAt: nil, audioPosition: 0, durationSeconds: nil,
      ebookProgress: 0.3, audioChapters: Self.chapters, ebookContents: Self.contents)
    #expect(noLength.alignedEbookPlace == nil)
  }
}
