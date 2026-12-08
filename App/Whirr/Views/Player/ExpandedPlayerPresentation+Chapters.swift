import PlayerCore
import SyncEngine

extension ExpandedPlayerPresentation {

  /// Resolves chapters for the item shown by the player. A matching live item is authoritative,
  /// including an empty map; until then the retained item-detail map is the fallback. The identity
  /// gate keeps a previous item's chapters out of this player's row while a new item prepares.
  static func resolvedChapterMap(
    itemID: String, episodeID: String? = nil, loadedItemID: String?,
    loadedEpisodeID: String? = nil, playerItem: PlayerItem?, fallbackChapterMap: PlaybackChapterMap?
  ) -> PlaybackChapterMap? {
    livePlayerItem(
      itemID: itemID, episodeID: episodeID, loadedItemID: loadedItemID,
      loadedEpisodeID: loadedEpisodeID, playerItem: playerItem
    )?.chapters ?? fallbackChapterMap
  }

  /// Converts the item-detail chapter projection into the player-facing map. The projection has
  /// no server chapter id, so its position in the response serves as the id; a chapter selected
  /// on cold load goes through `PlaybackModel.startOrSeek`, not a PlayerCore chapter intent.
  static func playbackChapterMap(from extras: ItemDetailExtras?) -> PlaybackChapterMap? {
    guard let extras else { return nil }
    return PlaybackChapterMap(
      chapters: extras.chapters.enumerated().map { index, chapter in
        PlayerCore.PlaybackChapter(
          id: "metadata-\(index)", title: chapter.title, start: chapter.start, end: chapter.end)
      })
  }

  /// Whether chapter-only affordances (the Chapters quick action, the scrubber's chapter-scoped
  /// span) should be enabled. Unlike transport, these cannot prepare a session on demand. They
  /// read `PlayerState.item?.chapters`, which is only populated once a live session exists.
  /// `chapterMap` must already be `nil` unless the live session's item matches the one displayed
  /// (the caller's job). A chapterless book's empty map is treated the same as no map.
  static func isChapterAffordanceEnabled(chapterMap: PlaybackChapterMap?) -> Bool {
    guard let chapterMap else { return false }
    return chapterMap.chapters.isEmpty == false
  }

  /// What the chapter row beneath title/author renders. Unlike `isChapterAffordanceEnabled`, it
  /// must tell "not resolved yet" from "confirmed no chapters", which `chapterMap` carries: `nil`
  /// is unresolved, an empty map is none, a non-empty map shows the current chapter.
  nonisolated enum ChapterRowState: Equatable {
    /// A podcast episode never draws this control (an ABS episode carries no chapter map).
    /// Nothing stands in for the row's height: the page absorbs the difference in the cover above
    /// the band, so an episode and a book put the controls in the same place.
    case hidden
    /// Chapter metadata has not resolved yet: the one-line slot is reserved (disabled, generic
    /// label) so title/scrubber placement does not jump once it arrives.
    case reserved
    /// An empty chapter map: a confirmed none, so the control is omitted rather than left
    /// permanently disabled. Height is absorbed as for `.hidden`.
    case chapterless
    /// A live, non-empty chapter map: enabled, showing the current chapter's title, "Chapter N"
    /// when it has none, or a generic label when the playhead sits in a gap no chapter covers.
    /// `label` is the compact display form (`ChapterTitleFormatting`); `spokenLabel` keeps the
    /// title as published for VoiceOver.
    case current(label: String, spokenLabel: String)
  }

  /// Which states draw a chapter control. A podcast episode has no chapters and a chapterless book
  /// is a confirmed none, so neither gets one or holds the row's height open. The cover above the
  /// band takes the difference (`ExpandedPlayerView.coverSize`), keeping the scrubber and
  /// transport still.
  nonisolated static func chapterRowDrawsControl(for state: ChapterRowState) -> Bool {
    switch state {
    case .hidden, .chapterless: false
    case .reserved, .current: true
    }
  }

  /// The chapter row's accessibility hint, shared rather than repeated at each call site.
  static let chapterRowAccessibilityHint = "Shows all chapters."

  /// The chapter jumps belong to the chapter row, not the transport controls. Symbols and spoken
  /// copy stay together so the two directions cannot drift apart.
  nonisolated enum ChapterNavigationDirection: Equatable {
    case previous
    case next

    var systemImage: String {
      switch self {
      case .previous: "backward.end.fill"
      case .next: "forward.end.fill"
      }
    }

    var accessibilityLabel: String {
      switch self {
      case .previous: "Previous chapter"
      case .next: "Next chapter"
      }
    }

    var accessibilityHint: String {
      switch self {
      case .previous: "Restarts this chapter, or goes to the previous one."
      case .next: "Goes to the start of the next chapter."
      }
    }
  }

  /// Resolves `ChapterRowState`. `currentChapter` should be `chapterMap?.currentChapter(at:)` at
  /// the displayed playhead, passed in so the caller's playhead resolution (live vs. retained
  /// projection) stays the single source of truth.
  static func chapterRowState(
    episodeID: String?, chapterMap: PlaybackChapterMap?, currentChapter: PlayerCore.PlaybackChapter?
  ) -> ChapterRowState {
    guard episodeID == nil else { return .hidden }
    guard let chapterMap else { return .reserved }
    guard chapterMap.chapters.isEmpty == false else { return .chapterless }
    guard let currentChapter else { return .current(label: "Chapters", spokenLabel: "Chapters") }
    let index = chapterMap.chapters.firstIndex(of: currentChapter) ?? 0
    let title = currentChapter.title ?? "Chapter \(index + 1)"
    return .current(label: ChapterTitleFormatting.compact(title), spokenLabel: title)
  }
}
