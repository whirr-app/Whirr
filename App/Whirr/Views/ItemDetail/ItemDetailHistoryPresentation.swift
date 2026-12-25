import AppModel
import Foundation
import PlayerCore
import SyncEngine

/// The book a history list is drawn against: its chapters, for naming where a sitting was, and its
/// length, for the bar. Always built from a `PlaybackChapterMap`, never raw `ItemChapterInfo`,
/// because the map is what guarantees valid chapters sorted by start (server order can be neither).
struct ItemDetailHistoryBook: Equatable {
  let chapterMap: PlaybackChapterMap?
  let durationSeconds: Double?

  static let none = ItemDetailHistoryBook(chapterMap: nil, durationSeconds: nil)

  /// Empty for a podcast or a book without chapters.
  var chapters: [PlaybackChapter] { chapterMap?.chapters ?? [] }

  /// The duration when it is a usable number, else the last chapter's end, else nil (no bar).
  /// An ebook-only item reports 0, which counts as unknown.
  var lengthSeconds: Double? {
    if let durationSeconds, durationSeconds.isFinite, durationSeconds > 0 { return durationSeconds }
    guard let end = chapters.last?.end, end > 0 else { return nil }
    return end
  }
}

/// One calendar day of the history list.
struct ItemDetailHistoryDay: Identifiable, Equatable {
  /// The start of the day.
  let id: Date
  let title: String
  /// Newest first.
  let sittings: [ItemDetailHistorySitting]
}

/// One or more back-to-back sessions read as a single sitting.
struct ItemDetailHistorySitting: Identifiable, Equatable {
  /// The newest session's id: unique per item, and the row's accessibility-identifier suffix.
  let id: String
  let clockLabel: String
  /// The chapters covered ("A → B", or one title); nil without chapters or recorded positions.
  let placeLabel: String?
  /// Where the sitting played, as fractions of the book, sorted and non-overlapping.
  let spans: [ClosedRange<Double>]
  let summaryLabel: String
  let accessibilityLabel: String
  /// Where tapping the row resumes: the first session's start.
  let resumePosition: Double
}

/// Turns `ItemHistoryModel`'s entries into days of sittings, newest first.
/// No label joins two facts with a middle dot; the
/// `listening-history-no-middle-dot` source rule holds that line.
enum ItemDetailHistoryPresentation {
  /// A session joins the sitting before it when it starts within this long of that session's
  /// estimated end. The end is estimated as start plus time listened, which undercounts a
  /// paused session, so the error leans towards not merging.
  static let sittingGap: TimeInterval = 10 * 60

  static func days(
    entries: [ListeningHistoryEntry], book: ItemDetailHistoryBook,
    now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current
  ) -> [ItemDetailHistoryDay] {
    let formatters = Formatters(calendar: calendar, locale: locale)
    var days: [ItemDetailHistoryDay] = []
    for group in sittingGroups(entries, calendar: calendar).reversed() {
      let dayStart = calendar.startOfDay(for: group[0].startedAt)
      let sitting = makeSitting(group, book: book, now: now, calendar: calendar, formatters: formatters)
      if let last = days.last, last.id == dayStart {
        days[days.count - 1] = ItemDetailHistoryDay(
          id: dayStart, title: last.title, sittings: last.sittings + [sitting])
      } else {
        let title = dayTitle(for: dayStart, now: now, calendar: calendar, formatters: formatters)
        days.append(ItemDetailHistoryDay(id: dayStart, title: title, sittings: [sitting]))
      }
    }
    return days
  }

  /// Sittings in chronological order, each a chronological list of its sessions. Entries arrive
  /// newest first, so on equal start times the later one in the input is the older session.
  static func sittingGroups(
    _ entries: [ListeningHistoryEntry], calendar: Calendar
  ) -> [[ListeningHistoryEntry]] {
    let chronological = entries.enumerated().sorted { lhs, rhs in
      lhs.element.startedAt == rhs.element.startedAt
        ? lhs.offset > rhs.offset : lhs.element.startedAt < rhs.element.startedAt
    }.map(\.element)
    var groups: [[ListeningHistoryEntry]] = []
    for entry in chronological {
      if let previous = groups.last?.last, let first = groups.last?.first,
        calendar.isDate(entry.startedAt, inSameDayAs: first.startedAt),
        entry.startedAt.timeIntervalSince(previous.startedAt) <= previous.listenedSeconds + sittingGap
      {
        groups[groups.count - 1].append(entry)
      } else {
        groups.append([entry])
      }
    }
    return groups
  }

  private static func makeSitting(
    _ sessions: [ListeningHistoryEntry], book: ItemDetailHistoryBook, now: Date, calendar: Calendar,
    formatters: Formatters
  ) -> ItemDetailHistorySitting {
    let first = sessions[0]
    let recorded = sessions.filter(isRecorded)
    let clock = formatters.clock.string(from: first.startedAt)
    let place = placeLabel(recorded, chapters: book.chapters)
    let summary = summaryLabel(sessions, isRecorded: recorded.isEmpty == false)
    let spokenDay =
      dayPrefix(for: first.startedAt, now: now, calendar: calendar)
      ?? formatters.spokenDay.string(from: first.startedAt)
    let spoken = [
      "\(spokenDay), \(clock).",
      place.map { "\($0.replacingOccurrences(of: " → ", with: " to "))." },
      "\(summary).",
    ]
    return ItemDetailHistorySitting(
      id: sessions[sessions.count - 1].sessionId,
      clockLabel: clock,
      placeLabel: place,
      spans: spans(recorded, lengthSeconds: book.lengthSeconds),
      summaryLabel: summary,
      accessibilityLabel: spoken.compactMap { $0 }.joined(separator: " "),
      resumePosition: first.startPosition
    )
  }

  /// A session the server returned with no positions reads as 00:00 → 00:00 though time was
  /// listened; it says nothing about where in the book it was.
  nonisolated private static func isRecorded(_ entry: ListeningHistoryEntry) -> Bool {
    entry.startPosition != 0 || entry.endPosition != 0
  }

  // MARK: - Titles

  private static func dayTitle(
    for dayStart: Date, now: Date, calendar: Calendar, formatters: Formatters
  ) -> String {
    if let prefix = dayPrefix(for: dayStart, now: now, calendar: calendar) { return prefix }
    let sameYear = calendar.component(.year, from: dayStart) == calendar.component(.year, from: now)
    return (sameYear ? formatters.day : formatters.dayWithYear).string(from: dayStart)
  }

  private static func dayPrefix(for date: Date, now: Date, calendar: Calendar) -> String? {
    if calendar.isDate(date, inSameDayAs: now) { return "Today" }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
      calendar.isDate(date, inSameDayAs: yesterday)
    {
      return "Yesterday"
    }
    return nil
  }

  // MARK: - Place and spans

  private static func placeLabel(
    _ recorded: [ListeningHistoryEntry], chapters: [PlaybackChapter]
  ) -> String? {
    guard chapters.isEmpty == false,
      let earliest = recorded.map({ min($0.startPosition, $0.endPosition) }).min(),
      let latest = recorded.map({ max($0.startPosition, $0.endPosition) }).max()
    else { return nil }
    let from = chapterIndex(at: earliest, in: chapters)
    let to = chapterIndex(at: latest, in: chapters)
    let fromTitle = chapterTitle(at: from, in: chapters)
    return from == to ? fromTitle : "\(fromTitle) → \(chapterTitle(at: to, in: chapters))"
  }

  /// The last chapter starting at or before `position`, or the first for a position before it.
  /// Unlike `PlaybackChapterMap.currentChapter(at:)`, a gap or a position past the end still names
  /// a chapter.
  static func chapterIndex(at position: Double, in chapters: [PlaybackChapter]) -> Int {
    chapters.lastIndex { $0.start <= position } ?? 0
  }

  private static func chapterTitle(at index: Int, in chapters: [PlaybackChapter]) -> String {
    let title = chapters[index].title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return title.isEmpty ? "Chapter \(index + 1)" : title
  }

  static func spans(
    _ recorded: [ListeningHistoryEntry], lengthSeconds: Double?
  ) -> [ClosedRange<Double>] {
    guard let lengthSeconds, lengthSeconds > 0 else { return [] }
    let ranges = recorded.map { entry -> ClosedRange<Double> in
      let low = clampFraction(min(entry.startPosition, entry.endPosition) / lengthSeconds)
      let high = clampFraction(max(entry.startPosition, entry.endPosition) / lengthSeconds)
      return low...high
    }
    var merged: [ClosedRange<Double>] = []
    for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
      if let last = merged.last, range.lowerBound <= last.upperBound {
        merged[merged.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
      } else {
        merged.append(range)
      }
    }
    return merged
  }

  private static func clampFraction(_ value: Double) -> Double {
    value.isFinite ? min(max(value, 0), 1) : 0
  }

  // MARK: - Summary

  private static func summaryLabel(_ sessions: [ListeningHistoryEntry], isRecorded: Bool) -> String {
    let listened = sessions.reduce(0) { $0 + $1.listenedSeconds }
    // A sentence, so the length stays in words ("20 min"), on the chapter rows' truncation.
    var summary = "\(DurationText.long(max(listened, 1))) listened"
    if sessions.count > 1 { summary += " in \(sessions.count) sessions" }
    if isRecorded == false { summary += ", place not recorded" }
    return summary
  }

  // MARK: - Formatting

  /// Built once per `days` call, so one list render makes four formatters, not four per row.
  private struct Formatters {
    let day: DateFormatter
    let dayWithYear: DateFormatter
    let spokenDay: DateFormatter
    let clock: DateFormatter

    init(calendar: Calendar, locale: Locale) {
      func make(template: String?) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        if let template {
          formatter.setLocalizedDateFormatFromTemplate(template)
        } else {
          formatter.dateStyle = .none
          formatter.timeStyle = .short
        }
        return formatter
      }
      day = make(template: "EEEEdMMM")
      dayWithYear = make(template: "EEEEdMMMy")
      spokenDay = make(template: "EEEEdMMMM")
      clock = make(template: nil)
    }
  }
}
