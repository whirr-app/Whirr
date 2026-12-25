import AppModel
import Foundation
import Persistence
import Testing

@testable import Whirr

/// When Up Next starts for a playing audiobook, as Up Next shows it: a checkable item in its menu,
/// and the "Then:" line under Now Playing.
@Suite("Up Next chapter hand-off")
struct ListeningQueueSheetChapterHandOffTests {
  private typealias Presentation = ListeningQueueSheetPresentation

  private static let book = ListeningIdentity.audiobook(itemID: "book-1")!
  private static let episode = ListeningIdentity.podcastEpisode(itemID: "show", episodeID: "a")!
  private static let chapter = ListeningQueueChapter(start: 1_000, end: 2_000, title: "Two")

  private static func row(
    _ id: Int64, _ identity: ListeningIdentity, chapter: ListeningQueueChapter? = nil,
    tombstone: Bool = false
  ) -> ListeningQueueItem {
    ListeningQueueItem(
      id: id, position: Int(id) - 1, identity: identity, primaryTitle: "Row \(id)",
      secondaryTitle: "Secondary", category: identity.episodeID == nil ? .audiobook : .podcast,
      isTombstone: tombstone, chapter: chapter)
  }

  private static func handOff(
    handOffItemID: String? = "book-1",
    items: [ListeningQueueItem] = [Self.row(1, Self.episode)],
    playingQueueChapter: ListeningQueueChapter? = nil, afterChapter: Bool = false
  ) -> Presentation.ChapterHandOff? {
    Presentation.chapterHandOff(
      handOffItemID: handOffItemID, items: items,
      playingQueueChapter: playingQueueChapter, upNextAfterChapter: afterChapter)
  }

  // MARK: - The hand-off

  @Test("a playing audiobook with Up Next offers the choice, showing it")
  func chooseable() {
    #expect(Self.handOff() == .chooseable(isOn: false))
    #expect(Self.handOff(afterChapter: true) == .chooseable(isOn: true))
  }

  @Test("a queued chapter of this book first in Up Next already decides it")
  func frontChapterRowIsFixed() {
    let items = [Self.row(1, Self.book, chapter: Self.chapter), Self.row(2, Self.episode)]
    #expect(Self.handOff(items: items) == .fixed)
  }

  @Test("a playing queued chapter already decides it")
  func playingQueueChapterIsFixed() {
    #expect(Self.handOff(playingQueueChapter: Self.chapter) == .fixed)
  }

  @Test("a tombstone ahead of the first live row is skipped")
  func tombstoneSkipped() {
    let items = [
      Self.row(1, Self.episode, tombstone: true), Self.row(2, Self.book, chapter: Self.chapter),
    ]
    #expect(Self.handOff(items: items) == .fixed)
  }

  @Test("nothing to choose without an audiobook to hand off from, or with an empty Up Next")
  func hidden() {
    #expect(Self.handOff(handOffItemID: nil) == nil)
    #expect(Self.handOff(items: []) == nil)
    #expect(Self.handOff(items: [Self.row(1, Self.episode, tombstone: true)]) == nil)
  }

  // MARK: - The "Then:" line

  @Test("the Then line offers the choice, reads fixed when it is fixed, and is absent otherwise")
  func handOffLine() {
    #expect(Presentation.handOffLine(for: nil) == nil)
    #expect(Presentation.handOffLine(for: .chooseable(isOn: false)) == .choice(isAfterChapter: false))
    #expect(Presentation.handOffLine(for: .chooseable(isOn: true)) == .choice(isAfterChapter: true))
    #expect(Presentation.handOffLine(for: .fixed) == .fixed)
    #expect(Presentation.handOffLineText(.choice(isAfterChapter: false)) == "Then: When the Book Ends")
    #expect(Presentation.handOffLineText(.choice(isAfterChapter: true)) == "Then: After This Chapter")
    #expect(Presentation.handOffLineText(.fixed) == "Then: After This Chapter")
  }

  // MARK: - The player's cue

  @Test("the player marks the hand-off only on the page of the audiobook it is for")
  func playerCue() {
    #expect(
      Presentation.showsChapterHandOffCue(
        itemID: "book-1", episodeID: nil, handOffItemID: "book-1",
        upNextAfterChapter: true))
    #expect(
      Presentation.showsChapterHandOffCue(
        itemID: "book-1", episodeID: nil, handOffItemID: "book-1",
        upNextAfterChapter: false) == false)
    #expect(
      Presentation.showsChapterHandOffCue(
        itemID: "book-2", episodeID: nil, handOffItemID: "book-1",
        upNextAfterChapter: true) == false)
    #expect(Presentation.chapterHandOffCueValue == "Up Next after this chapter")
  }
}
