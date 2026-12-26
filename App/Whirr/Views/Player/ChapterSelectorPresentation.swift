import AppModel
import Foundation
import PlayerCore

struct ChapterSelectorRow: Identifiable, Equatable {
  let id: Int
  let chapter: PlaybackChapter
  let number: Int
  let title: String
  let partLabel: String?
  let displayTitle: String
  let startLabel: String
  let durationLabel: String
  /// `durationLabel` in words, for VoiceOver.
  let spokenDurationLabel: String
  let isCurrent: Bool
  let isCompleted: Bool
  /// What VoiceOver speaks for the row. Held here rather than assembled at the call site because
  /// whether the number is worth speaking depends on the title, and that is a presentation
  /// decision with a test rather than a format string.
  let accessibilityLabel: String

  /// `listPosition` is the list playhead, which trails the playing position by up to a minute; just
  /// after a chapter rollover it still sits in the previous chapter, so it counts as the start.
  func progress(at listPosition: Double) -> (fraction: Double, remaining: String)? {
    let span = chapter.end - chapter.start
    let position = max(listPosition, chapter.start)
    guard isCurrent, span.isFinite, span > 0, position <= chapter.end else {
      return nil
    }
    let remaining = chapter.end - position
    let label = remaining > 0 && remaining < 60 ? "<1 min" : DurationText.long(remaining)
    return ((position - chapter.start) / span, "\(label) left")
  }
}

/// The chapter list's rows, shared by the player's and the item-detail page's chapter sheets.
/// `currentTime` is `nil` when the item isn't the one actively playing, so every row reports
/// `isCurrent` `false` rather than inventing a played state.
nonisolated enum ChapterSelectorPresentation {
  /// `isFinished` is the item's server-synced finished flag. It completes every chapter regardless
  /// of position, and keeps them completed while a finished title is re-listened to: finished is
  /// a property of the item, not of the playhead.
  static func rows(
    chapters: [PlaybackChapter],
    currentTime: Double? = nil,
    isFinished: Bool = false
  ) -> [ChapterSelectorRow] {
    rows(
      chapters: chapters, currentIndex: currentIndex(in: chapters, at: currentTime),
      isFinished: isFinished)
  }

  /// The chapter holding `time`: the last whose span contains it, so a shared boundary belongs to
  /// the chapter it opens. Nil when nothing is playing or the time falls outside every chapter.
  /// The rows depend on the playhead only through this, so a list fed the index rather than the
  /// time changes once a chapter, not on every engine tick.
  static func currentIndex(in chapters: [PlaybackChapter], at time: Double?) -> Int? {
    time.flatMap { time in
      chapters.indices.last { chapters[$0].start <= time && time <= chapters[$0].end }
    }
  }

  /// The current chapter of a title that may not be loaded. `displayed` is the player's own
  /// position, nil when it holds another title or none; `persisted` is the saved progress, which
  /// is 0 for a title never started, and that is not a place in chapter 1.
  static func currentIndex(
    in chapters: [PlaybackChapter], displayed: Double?, persisted: Double
  ) -> Int? {
    currentIndex(in: chapters, at: displayed ?? (persisted > 0 ? persisted : nil))
  }

  static func rows(
    chapters: [PlaybackChapter],
    currentIndex: Int?,
    isFinished: Bool = false
  ) -> [ChapterSelectorRow] {
    chapters.enumerated().map { index, chapter in
      let number = index + 1
      let title = chapter.title?.trimmingCharacters(in: .whitespacesAndNewlines)
      let displayTitle = title.flatMap { $0.isEmpty ? nil : $0 } ?? "Chapter \(number)"

      let part = partHeading(displayTitle)
      return ChapterSelectorRow(
        id: index,
        chapter: chapter,
        number: number,
        title: displayTitle,
        partLabel: part?.label,
        displayTitle: part?.subtitle ?? displayTitle,
        startLabel: PlayerTimeFormatting.clock(chapter.start),
        durationLabel: duration(chapter.end - chapter.start),
        spokenDurationLabel: DurationText.long(max(chapter.end - chapter.start, 1)),
        isCurrent: index == currentIndex,
        isCompleted: isFinished || (currentIndex.map { index < $0 } ?? false),
        accessibilityLabel: spokenLabel(number: number, title: displayTitle)
      )
    }
  }

  /// Chapter metadata is flat. Split only numbered Part markers, preserving the source
  /// title for queue entries, playback and VoiceOver.
  private static func partHeading(_ title: String) -> (label: String, subtitle: String?)? {
    guard title.prefix(5).lowercased() == "part " else { return nil }
    let marker = /(?i)(part +([0-9]+|[a-z]+))(?: *[:–—-] *(.+))?/
    guard let match = title.wholeMatch(of: marker) else { return nil }
    let number = match.2.lowercased()
    let words = [
      "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
      "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen",
      "eighteen", "nineteen", "twenty",
    ]
    let roman = /x{0,3}(?:ix|iv|v?i{0,3})/
    guard Int(number) != nil || words.contains(number) || number.wholeMatch(of: roman) != nil else {
      return nil
    }
    return (String(match.1), match.3.map { String($0) })
  }

  /// The row's spoken label. The number is dropped only when the title already opens with this
  /// row's number. A title of "Chapter 12" on row five still gets the prefix: the listener needs
  /// their position in the list, which a source-assigned chapter number does not supply.
  static func spokenLabel(number: Int, title: String) -> String {
    title.hasPrefix("Chapter \(number)")
      && title.dropFirst("Chapter \(number)".count).first.map { $0.isNumber == false } != false
      ? title
      : "Chapter \(number), \(title)"
  }

  /// "42m"/"2h", truncating exactly as an episode length does.
  static func duration(_ seconds: Double) -> String {
    DurationText.short(max(seconds, 1))
  }
}
