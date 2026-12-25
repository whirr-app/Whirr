import AppModel
import Persistence

/// When Up Next starts for a playing audiobook: at the end of the book, or of the playing chapter.
/// Up Next shows it as the "Then:" line
/// under Now Playing, not as a row of its own. Pure: no view, no environment, no playhead, so
/// the sheet that draws it never redraws on a tick.
nonisolated extension ListeningQueueSheetPresentation {
  enum ChapterHandOff: Sendable, Equatable {
    /// Up Next already starts at this chapter's end: a chapter of this book is first in Up Next,
    /// or the playing chapter was itself queued.
    case fixed
    /// The listener's choice, `PlaybackModel.upNextAfterChapter`.
    case chooseable(isOn: Bool)
  }

  /// Nil without an audiobook to hand off from (`PlaybackModel.chapterHandOffItemID`, which before
  /// the first play is the book the player shows), or with no live row to start. In the book's
  /// last chapter the choice is still offered: its end is the book's, so the book finishes and Up
  /// Next starts as it would anyway.
  static func chapterHandOff(
    handOffItemID: String?, items: [ListeningQueueItem],
    playingQueueChapter: ListeningQueueChapter?, upNextAfterChapter: Bool
  ) -> ChapterHandOff? {
    guard let handOffItemID, let front = items.first(where: { $0.isTombstone == false })
    else { return nil }
    if PlaybackModel.frontStopsAtPlayingChapter(front, loadedItemID: handOffItemID)
      || playingQueueChapter != nil
    {
      return .fixed
    }
    return .chooseable(isOn: upNextAfterChapter)
  }

  /// The "Then:" line under Now Playing, which says when Up Next starts. A choice the listener
  /// makes is a two-option menu; a fixed hand-off is read-only. Absent for episodes and with
  /// nothing to start.
  enum HandOffLine: Sendable, Equatable {
    case choice(isAfterChapter: Bool)
    case fixed
  }

  static func handOffLine(for handOff: ChapterHandOff?) -> HandOffLine? {
    switch handOff {
    case .fixed: .fixed
    case .chooseable(let isOn): .choice(isAfterChapter: isOn)
    case nil: nil
    }
  }

  /// "Then: After This Chapter".
  static func handOffLineText(_ line: HandOffLine) -> String {
    switch line {
    case .fixed, .choice(isAfterChapter: true): "\(handOffPrefix): \(chapterHandOffNextLabel)"
    case .choice(isAfterChapter: false): "\(handOffPrefix): \(handOffBookEndsLabel)"
    }
  }

  static let chapterHandOffNextLabel = "After This Chapter"
  static let handOffPrefix = "Then"
  static let handOffBookEndsLabel = "When the Book Ends"
  static let handOffMenuHint = "Chooses when Up Next starts."

  // MARK: - The player's cue

  /// Whether the player's chapter row marks the hand-off: only on the page of the audiobook it is
  /// for. A glyph on the row, not a line of its own, so the measured band keeps its
  /// height.
  static func showsChapterHandOffCue(
    itemID: String, episodeID: String?, handOffItemID: String?, upNextAfterChapter: Bool
  ) -> Bool {
    upNextAfterChapter && episodeID == nil && itemID == handOffItemID
  }

  static let chapterHandOffSymbol = "forward.end"
  static let chapterHandOffCueValue = "Up Next after this chapter"
}
